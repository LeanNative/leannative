#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""
Apple SDK Objective-C / C / CoreGraphics / UIKit / AppKit / Security binding generator
for `lean-silicon`.

Invokes `xcrun clang -Xclang -ast-dump=json -fsyntax-only` against the real installed
iOS (`iphoneos`) and macOS (`macosx`) SDK headers and emits strongly-typed Lean 4
adapter bindings (`LeanSilicon/ObjC/GeneratedBindings.lean`) containing:
  - Exact ARM64 C struct layouts (`CGPoint`, `CGSize`, `CGRect`, `UIEdgeInsets`) with
    byte offsets, total sizes, alignments, and AAPCS64 HFA classification (`2×f64`/`4×f64`).
  - Exact Apple SDK enum & constant values from Foundation, UIKit, AppKit, AE, Security.
  - Exact Objective-C class hierarchies, selectors, method ABI signatures, and ObjC
    runtime type-encoding strings for the core Apple frameworks used by MailVault.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from dataclasses import dataclass, field
from typing import Any, Dict, List, Optional, Set, Tuple


CORE_CLASSES: List[Tuple[str, str]] = [
    # Foundation (core 8 requested + MailVault companions)
    ("NSObject", "Foundation"),
    ("NSString", "Foundation"),
    ("NSMutableString", "Foundation"),
    ("NSArray", "Foundation"),
    ("NSMutableArray", "Foundation"),
    ("NSDictionary", "Foundation"),
    ("NSMutableDictionary", "Foundation"),
    ("NSData", "Foundation"),
    ("NSNumber", "Foundation"),
    ("NSURL", "Foundation"),
    ("NSURLSession", "Foundation"),
    ("NSNotificationCenter", "Foundation"),
    ("NSJSONSerialization", "Foundation"),
    ("NSThread", "Foundation"),
    ("NSBundle", "Foundation"),
    ("NSAppleEventManager", "Foundation"),
    ("NSAppleEventDescriptor", "Foundation"),
    # UIKit (core 10 requested + MailVault companions)
    ("UIResponder", "UIKit"),
    ("UIApplication", "UIKit"),
    ("UIScene", "UIKit"),
    ("UISceneConfiguration", "UIKit"),
    ("UISceneSession", "UIKit"),
    ("UISceneSizeRestrictions", "UIKit"),
    ("UIWindow", "UIKit"),
    ("UIWindowScene", "UIKit"),
    ("UIView", "UIKit"),
    ("UILabel", "UIKit"),
    ("UIButton", "UIKit"),
    ("UIViewController", "UIKit"),
    ("UINavigationController", "UIKit"),
    ("UIColor", "UIKit"),
    ("UIFont", "UIKit"),
    ("UIMenuSystem", "UIKit"),
    ("UICommand", "UIKit"),
    ("UIScreen", "UIKit"),
    # AppKit (core 4 requested + MailVault companions)
    ("NSApplication", "AppKit"),
    ("NSView", "AppKit"),
    ("NSControl", "AppKit"),
    ("NSButton", "AppKit"),
    ("NSImage", "AppKit"),
    ("NSMenu", "AppKit"),
    ("NSMenuItem", "AppKit"),
    ("NSStatusBar", "AppKit"),
    ("NSStatusItem", "AppKit"),
    ("NSStatusBarButton", "AppKit"),
]

CORE_CLASS_NAMES: Set[str] = {c for c, _ in CORE_CLASSES}
CORE_CLASS_FRAMEWORK: Dict[str, str] = dict(CORE_CLASSES)

TARGET_STRUCTS: List[str] = ["CGPoint", "CGSize", "CGRect", "UIEdgeInsets"]

TARGET_INT_CONSTANTS: List[Tuple[str, str]] = [
    # Foundation
    ("NSUTF8StringEncoding", "Foundation"),
    ("NSASCIIStringEncoding", "Foundation"),
    ("NSJSONReadingMutableContainers", "Foundation"),
    ("NSJSONReadingMutableLeaves", "Foundation"),
    ("NSJSONReadingFragmentsAllowed", "Foundation"),
    ("NSJSONWritingPrettyPrinted", "Foundation"),
    ("NSJSONWritingSortedKeys", "Foundation"),
    # UIKit
    ("UIViewAutoresizingNone", "UIKit"),
    ("UIViewAutoresizingFlexibleLeftMargin", "UIKit"),
    ("UIViewAutoresizingFlexibleWidth", "UIKit"),
    ("UIViewAutoresizingFlexibleRightMargin", "UIKit"),
    ("UIViewAutoresizingFlexibleTopMargin", "UIKit"),
    ("UIViewAutoresizingFlexibleHeight", "UIKit"),
    ("UIViewAutoresizingFlexibleBottomMargin", "UIKit"),
    ("UIUserInterfaceStyleUnspecified", "UIKit"),
    ("UIUserInterfaceStyleLight", "UIKit"),
    ("UIUserInterfaceStyleDark", "UIKit"),
    ("UIMenuElementAttributesDisabled", "UIKit"),
    ("UIMenuElementAttributesDestructive", "UIKit"),
    ("UIMenuElementAttributesHidden", "UIKit"),
    ("UIControlEventTouchUpInside", "UIKit"),
    ("UIControlEventValueChanged", "UIKit"),
    ("UIControlEventEditingChanged", "UIKit"),
    ("UIControlStateNormal", "UIKit"),
    ("UIControlStateHighlighted", "UIKit"),
    ("UIControlStateDisabled", "UIKit"),
    ("UIControlStateSelected", "UIKit"),
    ("UIButtonTypeSystem", "UIKit"),
    ("UIButtonTypeCustom", "UIKit"),
    ("UIBackgroundFetchResultNewData", "UIKit"),
    ("UIBackgroundFetchResultNoData", "UIKit"),
    ("UIBackgroundFetchResultFailed", "UIKit"),
    # AppKit
    ("NSApplicationActivationPolicyRegular", "AppKit"),
    ("NSApplicationActivationPolicyAccessory", "AppKit"),
    ("NSApplicationActivationPolicyProhibited", "AppKit"),
    ("NSControlStateValueOff", "AppKit"),
    ("NSControlStateValueOn", "AppKit"),
    ("NSControlStateValueMixed", "AppKit"),
    ("NSEventModifierFlagShift", "AppKit"),
    ("NSEventModifierFlagControl", "AppKit"),
    ("NSEventModifierFlagOption", "AppKit"),
    ("NSEventModifierFlagCommand", "AppKit"),
    ("NSUpArrowFunctionKey", "AppKit"),
    ("NSDownArrowFunctionKey", "AppKit"),
    ("NSLeftArrowFunctionKey", "AppKit"),
    ("NSRightArrowFunctionKey", "AppKit"),
    ("NSBackspaceCharacter", "AppKit"),
    ("NSDeleteCharacter", "AppKit"),
    ("NSCarriageReturnCharacter", "AppKit"),
    # AppleEvents
    ("kAEOpenApplication", "CoreServices"),
    ("keyAEPropData", "CoreServices"),
    ("keyAELaunchedAsLogInItem", "CoreServices"),
    # Security
    ("errSecSuccess", "Security"),
    ("errSecParam", "Security"),
    ("errSecAllocate", "Security"),
    ("errSecNotAvailable", "Security"),
    ("errSecDuplicateItem", "Security"),
    ("errSecItemNotFound", "Security"),
    ("errSecInteractionNotAllowed", "Security"),
    ("errSecDecode", "Security"),
    ("errSecAuthFailed", "Security"),
    ("kSecAccessControlUserPresence", "Security"),
    ("kSecAccessControlBiometryAny", "Security"),
    ("kSecAccessControlBiometryCurrentSet", "Security"),
    ("kSecAccessControlDevicePasscode", "Security"),
]

TARGET_FLOAT_CONSTANTS: List[Tuple[str, str]] = [
    ("NSVariableStatusItemLength", "AppKit"),
    ("NSSquareStatusItemLength", "AppKit"),
]

# ObjC runtime constants (from <objc/runtime.h>)
OBJC_RUNTIME_CONSTANTS: List[Tuple[str, int]] = [
    ("OBJC_ASSOCIATION_ASSIGN", 0),
    ("OBJC_ASSOCIATION_RETAIN_NONATOMIC", 1),
    ("OBJC_ASSOCIATION_COPY_NONATOMIC", 3),
    ("OBJC_ASSOCIATION_RETAIN", 0x301),
    ("OBJC_ASSOCIATION_COPY", 0x303),
]

LEAN_KEYWORDS: Set[str] = {
    "def", "theorem", "lemma", "structure", "inductive", "class", "instance",
    "where", "with", "match", "if", "then", "else", "let", "in", "do", "return",
    "for", "while", "break", "continue", "fun", "forall", "exists", "by", "have",
    "show", "from", "import", "export", "open", "namespace", "section", "end",
    "private", "protected", "public", "partial", "unsafe", "noncomputable",
    "opaque", "axiom", "constant", "variable", "universe", "set_option", "attribute",
    "deriving", "extends", "mutual", "rec", "macro", "syntax", "elab", "infix",
    "prefix", "postfix", "notation", "try", "catch", "finally", "throw", "pure",
    "Type", "Prop", "Sort", "true", "false", "init", "new", "class", "self", "super",
}


@dataclass
class FieldSpec:
    name: str
    c_type: str
    offset: int
    size: int
    abi_ty: str


@dataclass
class StructSpec:
    name: str
    size: int
    align: int
    hfa_f64_count: int
    fields: List[FieldSpec]
    flat_f64_fields: List[Tuple[str, int]]


@dataclass
class MethodSpec:
    selector: str
    is_class: bool
    ret_ty: str
    param_tys: List[str]
    param_names: List[str]
    type_encoding: str


@dataclass
class ClassSpec:
    name: str
    superclass: str
    framework: str
    methods: List[MethodSpec] = field(default_factory=list)


def dump_sdk_ast(sdk: str, target: str, imports: List[str]) -> Tuple[str, Dict[str, Any]]:
    sdk_path = subprocess.check_output(
        ["xcrun", "--sdk", sdk, "--show-sdk-path"], text=True
    ).strip()
    src = "\n".join(f"#import <{h}>" for h in imports) + "\n"
    proc = subprocess.run(
        [
            "xcrun",
            "clang",
            "-target",
            target,
            "-isysroot",
            sdk_path,
            "-x",
            "objective-c",
            "-Xclang",
            "-ast-dump=json",
            "-fsyntax-only",
            "-",
        ],
        input=src,
        text=True,
        capture_output=True,
        check=True,
    )
    return os.path.basename(sdk_path), json.loads(proc.stdout)


def eval_int_expr(node: Any) -> Optional[int]:
    if not isinstance(node, dict):
        return None
    kind = node.get("kind")
    if kind == "ConstantExpr" and "value" in node:
        try:
            return int(node["value"])
        except ValueError:
            return None
    if kind == "IntegerLiteral" and "value" in node:
        try:
            return int(node["value"])
        except ValueError:
            return None
    if kind == "CharacterLiteral" and "value" in node:
        try:
            return int(node["value"])
        except ValueError:
            return None
    if kind == "UnaryOperator":
        inner = node.get("inner", [])
        if inner:
            v = eval_int_expr(inner[0])
            if v is not None:
                op = node.get("opcode")
                if op == "-":
                    return -v
                if op == "+":
                    return v
                if op == "~":
                    return ~v
    if kind in ("ImplicitCastExpr", "CStyleCastExpr", "ParenExpr"):
        for ch in node.get("inner", []):
            v = eval_int_expr(ch)
            if v is not None:
                return v
    if kind == "BinaryOperator":
        inner = node.get("inner", [])
        if len(inner) == 2:
            l = eval_int_expr(inner[0])
            r = eval_int_expr(inner[1])
            op = node.get("opcode")
            if l is not None and r is not None:
                if op == "<<":
                    return l << r
                if op == ">>":
                    return l >> r
                if op == "|":
                    return l | r
                if op == "&":
                    return l & r
                if op == "+":
                    return l + r
                if op == "-":
                    return l - r
                if op == "*":
                    return l * r
    for ch in node.get("inner", []):
        v = eval_int_expr(ch)
        if v is not None:
            return v
    return None


def eval_float_expr(node: Any) -> Optional[float]:
    if not isinstance(node, dict):
        return None
    kind = node.get("kind")
    if kind == "FloatingLiteral" and "value" in node:
        try:
            return float(node["value"])
        except ValueError:
            return None
    if kind == "IntegerLiteral" and "value" in node:
        try:
            return float(int(node["value"]))
        except ValueError:
            return None
    if kind == "UnaryOperator":
        inner = node.get("inner", [])
        if inner:
            v = eval_float_expr(inner[0])
            if v is not None:
                if node.get("opcode") == "-":
                    return -v
                if node.get("opcode") == "+":
                    return v
    for ch in node.get("inner", []):
        v = eval_float_expr(ch)
        if v is not None:
            return v
    return None


def extract_constants(asts: List[Dict[str, Any]]) -> Tuple[Dict[str, int], Dict[str, float]]:
    wanted_i = {nm for nm, _ in TARGET_INT_CONSTANTS}
    wanted_f = {nm for nm, _ in TARGET_FLOAT_CONSTANTS}
    ints: Dict[str, int] = {}
    floats: Dict[str, float] = {}

    for ast in asts:
        for n in ast.get("inner", []):
            kind = n.get("kind")
            if kind == "EnumDecl":
                cur_val = 0
                for c in n.get("inner", []):
                    if c.get("kind") == "EnumConstantDecl":
                        nm = c.get("name", "")
                        v = eval_int_expr(c)
                        if v is not None:
                            cur_val = v
                        if nm in wanted_i and nm not in ints:
                            ints[nm] = cur_val
                        cur_val += 1
            elif kind == "VarDecl":
                nm = n.get("name", "")
                if nm in wanted_i and nm not in ints:
                    v = eval_int_expr(n)
                    if v is not None:
                        ints[nm] = v
                elif nm in wanted_f and nm not in floats:
                    fv = eval_float_expr(n)
                    if fv is not None:
                        floats[nm] = fv
    return ints, floats


def extract_structs(asts: List[Dict[str, Any]]) -> Dict[str, StructSpec]:
    raw_records: Dict[str, List[Tuple[str, str]]] = {}
    for ast in asts:
        for n in ast.get("inner", []):
            if (
                n.get("kind") == "RecordDecl"
                and n.get("name") in TARGET_STRUCTS
                and n.get("completeDefinition")
                and n["name"] not in raw_records
            ):
                fields_raw: List[Tuple[str, str]] = []
                for ch in n.get("inner", []):
                    if ch.get("kind") == "FieldDecl":
                        tinfo = ch.get("type", {})
                        dt = tinfo.get("desugaredQualType") or tinfo.get("qualType") or ""
                        fields_raw.append((ch.get("name", ""), dt.strip()))
                if fields_raw:
                    raw_records[n["name"]] = fields_raw

    resolved: Dict[str, StructSpec] = {}

    def resolve_struct(name: str) -> StructSpec:
        if name in resolved:
            return resolved[name]
        raw_fields = raw_records[name]
        fields: List[FieldSpec] = []
        flat_f64: List[Tuple[str, int]] = []
        off = 0
        max_align = 1
        all_f64 = True
        for fname, ctype in raw_fields:
            if ctype == "double":
                f_size, f_align, abi = 8, 8, ".f64"
                off = ((off + f_align - 1) // f_align) * f_align
                fields.append(FieldSpec(fname, ctype, off, f_size, abi))
                flat_f64.append((fname, off))
                off += f_size
                max_align = max(max_align, f_align)
            elif ctype.startswith("struct "):
                sub_name = ctype[len("struct ") :].strip()
                sub = resolve_struct(sub_name)
                f_size, f_align = sub.size, sub.align
                off = ((off + f_align - 1) // f_align) * f_align
                abi = f".hfaF64 {sub.hfa_f64_count}" if sub.hfa_f64_count > 0 else f'.structVal "{sub_name}" {f_size}'
                fields.append(FieldSpec(fname, ctype, off, f_size, abi))
                if sub.hfa_f64_count > 0:
                    for sf_name, sf_off in sub.flat_f64_fields:
                        flat_f64.append((f"{fname}.{sf_name}", off + sf_off))
                else:
                    all_f64 = False
                off += f_size
                max_align = max(max_align, f_align)
            else:
                all_f64 = False
                f_size, f_align = 8, 8
                off = ((off + f_align - 1) // f_align) * f_align
                fields.append(FieldSpec(fname, ctype, off, f_size, ".u64"))
                off += f_size
                max_align = max(max_align, f_align)
        total_size = ((off + max_align - 1) // max_align) * max_align
        hfa_cnt = len(flat_f64) if (all_f64 and 1 <= len(flat_f64) <= 4) else 0
        spec = StructSpec(
            name=name,
            size=total_size,
            align=max_align,
            hfa_f64_count=hfa_cnt,
            fields=fields,
            flat_f64_fields=flat_f64,
        )
        resolved[name] = spec
        return spec

    for s in TARGET_STRUCTS:
        if s in raw_records:
            resolve_struct(s)
    return resolved


def strip_qualifiers(t: str) -> str:
    t = t.strip()
    for tok in (
        "__kindof ",
        "_Nonnull",
        "_Nullable",
        "_Null_unspecified",
        "__strong",
        "__weak",
        "__autoreleasing",
        "__unsafe_unretained",
        "const ",
        "volatile ",
        "restrict ",
        "oneway ",
        "in ",
        "out ",
        "inout ",
        "bycopy ",
        "byref ",
    ):
        t = t.replace(tok, " ")
    return re.sub(r"\s+", " ", t).strip()


def classify_type(tinfo: Dict[str, Any]) -> Optional[Tuple[str, str, int]]:
    """
    Map a Clang JSON AST type dict to `(lean_abi_ty, objc_type_enc, stack_size_bytes)`.
    Returns None for exotic unsupported struct/vector types so generated bindings remain clean.
    """
    raw_q = strip_qualifiers(tinfo.get("qualType", ""))
    raw_d = strip_qualifiers(tinfo.get("desugaredQualType", raw_q))

    if raw_d == "void" or raw_q == "void":
        return (".void", "v", 0)
    if "(^" in raw_d or "(^" in raw_q or "^)" in raw_d:
        return (".block", "@?", 8)
    if raw_q == "BOOL" or raw_d in ("bool", "_Bool"):
        return (".bool", "B", 8)
    if raw_q in ("SEL", "struct objc_selector *") or raw_d == "struct objc_selector *":
        return (".sel", ":", 8)
    if raw_q == "Class" or raw_d == "struct objc_class *":
        return (".cls", "#", 8)
    if raw_q in ("id", "instancetype") or raw_q.startswith("id<") or raw_d in (
        "struct objc_object *",
        "id",
    ):
        return (".id", "@", 8)
    if raw_d in ("struct CGPoint", "CGPoint") or raw_q == "CGPoint":
        return (".hfaF64 2", "{CGPoint=dd}", 16)
    if raw_d in ("struct CGSize", "CGSize") or raw_q == "CGSize":
        return (".hfaF64 2", "{CGSize=dd}", 16)
    if raw_d in ("struct CGRect", "CGRect") or raw_q == "CGRect":
        return (".hfaF64 4", "{CGRect={CGPoint=dd}{CGSize=dd}}", 32)
    if raw_d in ("struct UIEdgeInsets", "UIEdgeInsets") or raw_q == "UIEdgeInsets":
        return (".hfaF64 4", "{UIEdgeInsets=dddd}", 32)
    if raw_d in ("struct NSDirectionalEdgeInsets", "NSDirectionalEdgeInsets") or raw_q == "NSDirectionalEdgeInsets":
        return (".hfaF64 4", "{NSDirectionalEdgeInsets=dddd}", 32)
    if raw_d in ("struct NSEdgeInsets", "NSEdgeInsets") or raw_q == "NSEdgeInsets":
        return (".hfaF64 4", "{NSEdgeInsets=dddd}", 32)
    if raw_d == "double":
        return (".f64", "d", 8)
    if raw_d == "float":
        return (".f32", "f", 8)
    if raw_d in ("long", "long long", "long int"):
        return (".i64", "q", 8)
    if raw_d in ("unsigned long", "unsigned long long", "unsigned long int"):
        return (".u64", "Q", 8)
    if raw_d in ("int", "signed int"):
        return (".i32", "i", 8)
    if raw_d in ("unsigned int",):
        return (".u32", "I", 8)
    if raw_d in ("short", "signed short"):
        return (".i16", "s", 8)
    if raw_d in ("unsigned short",):
        return (".u16", "S", 8)
    if raw_d in ("signed char", "char"):
        return (".i8", "c", 8)
    if raw_d in ("unsigned char",):
        return (".u8", "C", 8)
    if raw_d.startswith("enum "):
        return (".i64", "q", 8)
    # ObjC object pointers (NS*, UI*, CG*, CF*, etc.) vs C pointers
    if "*" in raw_d:
        base = raw_d.split("*")[0].strip()
        # Pointer to pointer (NSError **, id *, void **) or C struct/char pointer
        if raw_d.count("*") >= 2 or base in (
            "void",
            "char",
            "const char",
            "unsigned char",
            "signed char",
            "short",
            "unsigned short",
            "int",
            "unsigned int",
            "long",
            "unsigned long",
            "float",
            "double",
            "bool",
        ) or base.startswith("struct ") or base.startswith("const "):
            if base in ("char", "const char") and raw_d.count("*") == 1:
                return (".cstr", "*", 8)
            return (".ptr", "^v", 8)
        # Single pointer to ObjC class (possibly with protocol qualifiers)
        if re.match(r"^[A-Z][A-Za-z0-9_]*(\s*<[^>]*>)?$", base):
            return (".id", "@", 8)
        return (".ptr", "^v", 8)
    # Unknown by-value non-HFA struct (e.g. NSRange, CGAffineTransform, CATransform3D)
    if raw_d == "struct _NSRange" or raw_q == "NSRange":
        return (".u64Pair", "{_NSRange=QQ}", 16)
    return None


def is_unavailable_or_deprecated(decl: Dict[str, Any], platform: str) -> bool:
    for ch in decl.get("inner", []):
        kind = ch.get("kind")
        if kind == "UnavailableAttr":
            return True
        if kind == "DeprecatedAttr":
            return True
        if kind == "AvailabilityAttr":
            # In Clang JSON AST, AvailabilityAttr doesn't always expose platform fields cleanly;
            # keep if not explicitly marked unavailable.
            if ch.get("unavailable"):
                return True
    return False


def build_objc_encoding(ret_enc: str, param_encs: List[Tuple[str, int]]) -> str:
    # ARM64 ObjC type encoding: "<ret><total>@0:8<p0><off0>..."
    off = 16
    parts = ["@0", ":8"]
    for enc, sz in param_encs:
        parts.append(f"{enc}{off}")
        off += max(8, sz)
    return f"{ret_enc}{off}" + "".join(parts)


def extract_classes(ios_ast: Dict[str, Any], mac_ast: Dict[str, Any]) -> Dict[str, ClassSpec]:
    specs: Dict[str, ClassSpec] = {}
    seen_methods: Dict[str, Set[Tuple[bool, str]]] = {}

    def ensure_cls(name: str, superclass: str = "NSObject") -> ClassSpec:
        if name not in specs:
            specs[name] = ClassSpec(
                name=name,
                superclass=superclass,
                framework=CORE_CLASS_FRAMEWORK.get(name, "Foundation"),
            )
            seen_methods[name] = set()
        elif superclass and specs[name].superclass == "NSObject" and name != "NSObject":
            specs[name].superclass = superclass
        return specs[name]

    def process_ast(ast: Dict[str, Any], platform: str) -> None:
        for n in ast.get("inner", []):
            kind = n.get("kind")
            cls_name: Optional[str] = None
            super_name = "NSObject"
            if kind == "ObjCInterfaceDecl" and n.get("name") in CORE_CLASS_NAMES:
                cls_name = n["name"]
                sup = n.get("super")
                if isinstance(sup, dict) and sup.get("name"):
                    super_name = sup["name"]
                elif cls_name == "NSObject":
                    super_name = ""
                ensure_cls(cls_name, super_name)
            elif kind == "ObjCCategoryDecl":
                iface = n.get("interface", {})
                if iface.get("name") in CORE_CLASS_NAMES:
                    cls_name = iface["name"]
                    ensure_cls(cls_name)
            if not cls_name or not n.get("inner"):
                continue

            cspec = specs[cls_name]
            for ch in n["inner"]:
                if ch.get("kind") != "ObjCMethodDecl":
                    continue
                sel = ch.get("name", "")
                if not sel or sel.startswith("_"):
                    continue
                if ch.get("variadic"):
                    continue
                if is_unavailable_or_deprecated(ch, platform):
                    continue
                is_class = not ch.get("instance", True)
                key = (is_class, sel)
                if key in seen_methods[cls_name]:
                    continue
                ret_cls = classify_type(ch.get("returnType", {}))
                if ret_cls is None:
                    continue
                param_tys: List[str] = []
                param_names: List[str] = []
                param_encs: List[Tuple[str, int]] = []
                ok = True
                for sub in ch.get("inner", []):
                    if sub.get("kind") == "ParmVarDecl":
                        pc = classify_type(sub.get("type", {}))
                        if pc is None:
                            ok = False
                            break
                        param_tys.append(pc[0])
                        param_names.append(sub.get("name", "arg"))
                        param_encs.append((pc[1], pc[2]))
                if not ok:
                    continue
                seen_methods[cls_name].add(key)
                enc = build_objc_encoding(ret_cls[1], param_encs)
                cspec.methods.append(
                    MethodSpec(
                        selector=sel,
                        is_class=is_class,
                        ret_ty=ret_cls[0],
                        param_tys=param_tys,
                        param_names=param_names,
                        type_encoding=enc,
                    )
                )

    # Process iOS first for Foundation + UIKit, then macOS for AppKit + macOS Foundation extensions
    process_ast(ios_ast, "ios")
    process_ast(mac_ast, "macos")

    for cspec in specs.values():
        cspec.methods.sort(key=lambda m: (0 if m.is_class else 1, m.selector))
    return specs


def lean_ident_for_method(is_class: bool, selector: str) -> str:
    prefix = "cls_" if is_class else "sel_"
    ident = prefix + selector.replace(":", "_")
    ident = re.sub(r"[^A-Za-z0-9_]", "_", ident)
    if ident in LEAN_KEYWORDS:
        ident = ident + "_"
    return ident


def escape_lean_str(s: str) -> str:
    return s.replace("\\", "\\\\").replace('"', '\\"')


def format_i64_literal(v: int) -> str:
    if v < 0:
        return f"({v} : Int64)"
    return f"{v}"


def format_u64_literal(v: int) -> str:
    return f"0x{(v & 0xFFFFFFFFFFFFFFFF):X}"


def generate_lean(
    ios_sdk_name: str,
    mac_sdk_name: str,
    structs: Dict[str, StructSpec],
    int_consts: Dict[str, int],
    float_consts: Dict[str, float],
    classes: Dict[str, ClassSpec],
) -> str:
    lines: List[str] = []
    a = lines.append

    total_methods = sum(len(c.methods) for c in classes.values())

    a("/-!")
    a("  AUTO-GENERATED by `framework/native/scripts/objc-bindgen.py` via `xcrun clang -Xclang -ast-dump=json`.")
    a(f"  SDKs: {ios_sdk_name} (arm64-apple-ios17.0), {mac_sdk_name} (arm64-apple-macos14.0).")
    a(f"  Coverage: {len(classes)} Apple SDK classes, {total_methods} Objective-C methods/selectors,")
    a(f"  {len(structs)} CoreGraphics/UIKit C structs, {len(int_consts) + len(float_consts) + len(OBJC_RUNTIME_CONSTANTS)} SDK constants.")
    a("  Do not edit by hand; regenerate via `python3 framework/native/scripts/objc-bindgen.py`.")
    a("-/")
    a("")
    a("namespace LeanNativeObjC.Bindings")
    a("")
    a("/-- ARM64 Darwin Objective-C / C ABI type classification extracted from Clang AST. -/")
    a("inductive ObjcAbiTy where")
    a("  | void")
    a("  | id")
    a("  | cls")
    a("  | sel")
    a("  | bool")
    a("  | i8 | u8 | i16 | u16 | i32 | u32 | i64 | u64")
    a("  | f32 | f64")
    a("  | cstr")
    a("  | ptr")
    a("  | block")
    a("  /-- AAPCS64 Homogeneous Floating-point Aggregate of `count` `f64` lanes in `d0..d3` (`CGPoint`/`CGSize`=2, `CGRect`/`UIEdgeInsets`=4). -/")
    a("  | hfaF64 (count : Nat)")
    a("  /-- 16-byte integer pair (`NSRange` passed/returned in `x0, x1`). -/")
    a("  | u64Pair")
    a("  | structVal (name : String) (sizeBytes : Nat)")
    a("  deriving DecidableEq, Repr, Inhabited, BEq")
    a("")
    a("def ObjcAbiTy.hfaCount : ObjcAbiTy → Nat")
    a("  | .hfaF64 n => n")
    a("  | _ => 0")
    a("")
    a("def ObjcAbiTy.isFloatScalar : ObjcAbiTy → Bool")
    a("  | .f32 | .f64 => true")
    a("  | _ => false")
    a("")
    a("/-- Phantom-typed Objective-C object reference handle for a statically known Apple SDK class. -/")
    a("structure ObjRef (cls : String) where")
    a("  raw : UInt64")
    a("  deriving DecidableEq, Repr, Inhabited")
    a("")
    a("/-- Exact ARM64 C struct field layout extracted from Clang JSON AST. -/")
    a("structure FieldLayout where")
    a("  name : String")
    a("  cType : String")
    a("  offsetBytes : Nat")
    a("  sizeBytes : Nat")
    a("  abiTy : ObjcAbiTy")
    a("  deriving DecidableEq, Repr, Inhabited")
    a("")
    a("/-- Exact ARM64 C struct layout + AAPCS64 HFA lane count. -/")
    a("structure StructLayout where")
    a("  name : String")
    a("  sizeBytes : Nat")
    a("  alignBytes : Nat")
    a("  hfaF64Count : Nat")
    a("  fields : Array FieldLayout")
    a("  flatF64Offsets : Array (String × Nat)")
    a("  deriving DecidableEq, Repr, Inhabited")
    a("")
    a("/-- Strongly-typed Objective-C method descriptor (phantom-tagged by owning class name). -/")
    a("structure MethodSig (cls : String) where")
    a("  selector : String")
    a("  isClassMethod : Bool")
    a("  retTy : ObjcAbiTy")
    a("  paramTys : Array ObjcAbiTy")
    a("  typeEncoding : String")
    a("  deriving DecidableEq, Repr, Inhabited")
    a("")
    a("/-- Erased method entry stored in `ClassDesc` tables for runtime/codegen lookup. -/")
    a("structure ErasedMethodSig where")
    a("  selector : String")
    a("  isClassMethod : Bool")
    a("  retTy : ObjcAbiTy")
    a("  paramTys : Array ObjcAbiTy")
    a("  typeEncoding : String")
    a("  deriving DecidableEq, Repr, Inhabited")
    a("")
    a("def MethodSig.erase {cls : String} (m : MethodSig cls) : ErasedMethodSig :=")
    a("  { selector := m.selector, isClassMethod := m.isClassMethod,")
    a("    retTy := m.retTy, paramTys := m.paramTys, typeEncoding := m.typeEncoding }")
    a("")
    a("/-- Apple SDK Objective-C class metadata extracted from Clang JSON AST. -/")
    a("structure ClassDesc where")
    a("  name : String")
    a("  superclass : String")
    a("  framework : String")
    a("  methodCount : Nat")
    a("  deriving DecidableEq, Repr, Inhabited")
    a("")
    a("/-! ## CoreGraphics / UIKit C Struct Layouts (ARM64 AAPCS64 HFA) -/")
    a("")
    a("structure CGPoint where")
    a("  x : Float")
    a("  y : Float")
    a("  deriving Repr, Inhabited")
    a("")
    a("@[inline] def CGPoint.ofXY (x y : Float) : CGPoint := { x, y }")
    a("")
    a("structure CGSize where")
    a("  width : Float")
    a("  height : Float")
    a("  deriving Repr, Inhabited")
    a("")
    a("@[inline] def CGSize.ofWH (width height : Float) : CGSize := { width, height }")
    a("")
    a("structure CGRect where")
    a("  origin : CGPoint")
    a("  size : CGSize")
    a("  deriving Repr, Inhabited")
    a("")
    a("@[inline] def CGRect.ofXYWH (x y width height : Float) : CGRect :=")
    a("  { origin := { x, y }, size := { width, height } }")
    a("")
    a("structure UIEdgeInsets where")
    a("  top : Float")
    a("  left : Float")
    a("  bottom : Float")
    a("  right : Float")
    a("  deriving Repr, Inhabited")
    a("")
    a("@[inline] def UIEdgeInsets.ofTLBR (top left bottom right : Float) : UIEdgeInsets :=")
    a("  { top, left, bottom, right }")
    a("")

    layout_names = {
        "CGPoint": "cgPointLayout",
        "CGSize": "cgSizeLayout",
        "CGRect": "cgRectLayout",
        "UIEdgeInsets": "uiEdgeInsetsLayout",
    }
    for sname in TARGET_STRUCTS:
        sp = structs[sname]
        lname = layout_names[sname]
        a(f"def {lname} : StructLayout where")
        a(f'  name := "{sp.name}"')
        a(f"  sizeBytes := {sp.size}")
        a(f"  alignBytes := {sp.align}")
        a(f"  hfaF64Count := {sp.hfa_f64_count}")
        a("  fields := #[")
        for fl in sp.fields:
            a(
                f'    {{ name := "{fl.name}", cType := "{fl.c_type}", '
                f"offsetBytes := {fl.offset}, sizeBytes := {fl.size}, abiTy := {fl.abi_ty} }},"
            )
        a("  ]")
        flat_items = ", ".join(f'("{fn}", {fo})' for fn, fo in sp.flat_f64_fields)
        a(f"  flatF64Offsets := #[{flat_items}]")
        a("")

    a("def coreStructLayouts : Array StructLayout :=")
    a("  #[cgPointLayout, cgSizeLayout, cgRectLayout, uiEdgeInsetsLayout]")
    a("")

    a("/-! ## Apple SDK Enum & Runtime Constants (Extracted from Clang AST) -/")
    a("")
    a("namespace Constants")
    a("")
    for nm, fw in TARGET_INT_CONSTANTS:
        if nm in int_consts:
            val = int_consts[nm]
            if val < 0:
                a(f"/-- `{fw}` signed enum constant `{nm} = {val}`. -/")
                a(f"abbrev {nm} : Int64 := {format_i64_literal(val)}")
            else:
                a(f"/-- `{fw}` enum constant `{nm} = {val}` (`{format_u64_literal(val)}`). -/")
                a(f"abbrev {nm} : UInt64 := {format_u64_literal(val)}")
    for nm, fw in TARGET_FLOAT_CONSTANTS:
        if nm in float_consts:
            fv = float_consts[nm]
            import struct
            bits = struct.unpack("<Q", struct.pack("<d", fv))[0]
            a(f"/-- `{fw}` `CGFloat` constant `{nm} = {fv}` (IEEE-754 bits `0x{bits:016X}`). -/")
            a(f"abbrev {nm} : Float := {fv}")
            a(f"abbrev {nm}_bits : UInt64 := 0x{bits:016X}")
    a("")
    a("-- Objective-C runtime associated object policies (`<objc/runtime.h>`)")
    for nm, val in OBJC_RUNTIME_CONSTANTS:
        a(f"abbrev {nm} : UInt64 := 0x{val:X}")
    a("")
    a("-- Objective-C Block ABI flags (`<Block_private.h>`)")
    a("abbrev BLOCK_HAS_COPY_DISPOSE : UInt32 := 0x02000000")
    a("abbrev BLOCK_IS_GLOBAL        : UInt32 := 0x10000000")
    a("abbrev BLOCK_HAS_STRET        : UInt32 := 0x20000000")
    a("abbrev BLOCK_HAS_SIGNATURE    : UInt32 := 0x40000000")
    a("")
    a("end Constants")
    a("")

    a("/-! ## Strongly-Typed Apple SDK Class & Selector Bindings -/")
    a("")

    for cname, _ in CORE_CLASSES:
        if cname not in classes:
            continue
        cspec = classes[cname]
        a(f"namespace {cname}")
        a(f'def className : String := "{cspec.name}"')
        a(f'def superclassName : String := "{cspec.superclass}"')
        a(f'def frameworkName : String := "{cspec.framework}"')
        a(
            f'def desc : ClassDesc := {{ name := "{cspec.name}", superclass := "{cspec.superclass}", '
            f'framework := "{cspec.framework}", methodCount := {len(cspec.methods)} }}'
        )
        used_idents: Set[str] = {"className", "superclassName", "frameworkName", "desc"}
        for m in cspec.methods:
            ident = lean_ident_for_method(m.is_class, m.selector)
            if ident in used_idents:
                suffix = 2
                while f"{ident}_{suffix}" in used_idents:
                    suffix += 1
                ident = f"{ident}_{suffix}"
            used_idents.add(ident)
            ptys = ", ".join(m.param_tys)
            ic = "true" if m.is_class else "false"
            sel_esc = escape_lean_str(m.selector)
            enc_esc = escape_lean_str(m.type_encoding)
            a(
                f'abbrev {ident} : MethodSig "{cspec.name}" := '
                f'{{ selector := "{sel_esc}", isClassMethod := {ic}, '
                f'retTy := {m.ret_ty}, paramTys := #[{ptys}], typeEncoding := "{enc_esc}" }}'
            )
        a(f"end {cname}")
        a("")

    a("/-- Registry of all generated Apple SDK classes. -/")
    a("def allClasses : Array ClassDesc := #[")
    for cname, _ in CORE_CLASSES:
        if cname in classes:
            a(f"  {cname}.desc,")
    a("]")
    a("")
    a("end LeanNativeObjC.Bindings")
    a("")
    return "\n".join(lines)


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Generate Lean 4 Objective-C bindings from Apple SDK headers via Clang JSON AST."
    )
    default_out = os.path.normpath(
        os.path.join(
            os.path.dirname(os.path.abspath(__file__)),
            "..",
            "..",
            "lean",
            "LeanNativeObjC",
            "Bindings.lean",
        )
    )
    parser.add_argument("--out", default=default_out, help="Output Lean file path")
    parser.add_argument("--stats", action="store_true", help="Print extraction statistics")
    args = parser.parse_args()

    ios_sdk, ios_ast = dump_sdk_ast(
        "iphoneos",
        "arm64-apple-ios17.0",
        ["Foundation/Foundation.h", "UIKit/UIKit.h", "Security/Security.h"],
    )
    mac_sdk, mac_ast = dump_sdk_ast(
        "macosx",
        "arm64-apple-macos14.0",
        ["Foundation/Foundation.h", "AppKit/AppKit.h", "Security/Security.h"],
    )

    structs = extract_structs([ios_ast, mac_ast])
    missing_structs = [s for s in TARGET_STRUCTS if s not in structs]
    if missing_structs:
        sys.stderr.write(f"objc-bindgen.py: missing structs: {missing_structs}\n")
        return 1

    int_consts, float_consts = extract_constants([ios_ast, mac_ast])
    classes = extract_classes(ios_ast, mac_ast)

    missing_cls = [c for c, _ in CORE_CLASSES if c not in classes]
    if missing_cls:
        sys.stderr.write(f"objc-bindgen.py: missing classes: {missing_cls}\n")
        return 1

    lean_src = generate_lean(ios_sdk, mac_sdk, structs, int_consts, float_consts, classes)
    os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
    with open(args.out, "w", encoding="utf-8") as f:
        f.write(lean_src)

    total_methods = sum(len(c.methods) for c in classes.values())
    total_consts = len(int_consts) + len(float_consts) + len(OBJC_RUNTIME_CONSTANTS)
    print(
        f"objc-bindgen.py: generated {args.out} "
        f"({len(classes)} classes, {total_methods} methods, {len(structs)} HFA structs, "
        f"{total_consts} SDK constants, {lean_src.count(chr(10))} LOC)"
    )
    if args.stats:
        for sname in TARGET_STRUCTS:
            sp = structs[sname]
            print(
                f"  struct {sp.name}: size={sp.size}B align={sp.align}B hfa=f64x{sp.hfa_f64_count} "
                f"fields={[(f.name, f.offset) for f in sp.fields]}"
            )
        missing_i = [nm for nm, _ in TARGET_INT_CONSTANTS if nm not in int_consts]
        missing_f = [nm for nm, _ in TARGET_FLOAT_CONSTANTS if nm not in float_consts]
        if missing_i or missing_f:
            print(f"  note: missing constants: int={missing_i}, float={missing_f}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
