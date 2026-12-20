/-
  Copyright (c) 2026 Alex Newman. All rights reserved.
  SPDX-License-Identifier: AGPL-3.0-or-later
-/
import LeanNativeObjC.DarwinRt.FFI

/-!
  # LeanNativeObjC.DarwinRt.PosixIO

  Apple Darwin POSIX IO, stdio handles, filesystem (`stat`/`lstat`/`mkdir`/`rmdir`/
  `unlink`/`rename`/`opendir`/`readdir`), environment (`getenv`), wall clock
  (`clock_gettime`), and CSPRNG (`arc4random_buf`).

  Eliminates 100% of `io.cpp.o` and 100% of `libuv.a` (22 members, 36.6 KB) on ARM64
  Darwin with zero C and zero C++.
-/

set_option compiler.extract_closed false

namespace LeanNativeObjC.DarwinRt.PosixIO

open LeanNativeObjC.DarwinRt.FFI

-- `strerror` from Darwin libSystem
@[extern "strerror"] opaque c_strerror (errnum : UInt32) : BaseIO UInt64

-- `Init.System.IOError` exported constructors (defined in `libLeanStdSilicon.a`)
@[extern "lean_mk_io_error_already_exists_file"]     opaque mkErrAlreadyExistsFile     (fn : UInt64) (c : UInt32) (d : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_already_exists"]          opaque mkErrAlreadyExists         (c : UInt32) (d : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_inappropriate_type_file"] opaque mkErrInappropriateTypeFile (fn : UInt64) (c : UInt32) (d : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_inappropriate_type"]      opaque mkErrInappropriateType     (c : UInt32) (d : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_interrupted"]             opaque mkErrInterrupted           (fn : UInt64) (c : UInt32) (d : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_invalid_argument_file"]   opaque mkErrInvalidArgFile        (fn : UInt64) (c : UInt32) (d : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_invalid_argument"]        opaque mkErrInvalidArg            (c : UInt32) (d : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_no_file_or_directory"]    opaque mkErrNoFileOrDir           (fn : UInt64) (c : UInt32) (d : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_no_such_thing"]           opaque mkErrNoSuchThing           (c : UInt32) (d : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_permission_denied_file"]  opaque mkErrPermDeniedFile        (fn : UInt64) (c : UInt32) (d : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_permission_denied"]       opaque mkErrPermDenied            (c : UInt32) (d : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_resource_exhausted_file"] opaque mkErrResExhaustedFile      (fn : UInt64) (c : UInt32) (d : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_resource_exhausted"]      opaque mkErrResExhausted          (c : UInt32) (d : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_resource_busy"]           opaque mkErrResBusy               (c : UInt32) (d : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_resource_vanished"]       opaque mkErrResVanished           (c : UInt32) (d : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_time_expired"]            opaque mkErrTimeExpired           (c : UInt32) (d : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_unsupported_operation"]   opaque mkErrUnsupportedOp         (c : UInt32) (d : UInt64) : BaseIO UInt64
@[extern "lean_mk_io_error_other_error"]             opaque mkErrOther                 (c : UInt32) (d : UInt64) : BaseIO UInt64

def __ls_globals : Array (String × Nat × Bool × Array UInt8) := #[
  ("g_darwin_io_once",       16, false, applePthreadOnceInitBytes),
  ("g_darwin_handle_ext_cls", 8, false, #[]),
  ("g_darwin_stdin_stream",   8, false, #[]),
  ("g_darwin_stdout_stream",  8, false, #[]),
  ("g_darwin_stderr_stream",  8, false, #[])
]

/-! ## 1. Error Decoding & `IO.Result` Printing -/

@[export lean_decode_io_error]
def decodeIoError (errnum : UInt32) (optFname : UInt64) : BaseIO UInt64 := do
  let errCstr ← c_strerror errnum
  let msgPtr ← if errCstr != 0 then pure errCstr else cstr "unknown error"
  let details ← rt_mk_string msgPtr
  let hasFn := optFname != 0 && !isScalar optFname
  let fnStr ←
    if hasFn then do
      let s ← loadU64 optFname 8
      leanInc s
      pure s
    else
      pure 0
  if errnum == 2 then -- ENOENT
    if hasFn then mkErrNoFileOrDir fnStr errnum details else mkErrNoSuchThing errnum details
  else if errnum == 13 || errnum == 1 then -- EACCES / EPERM
    if hasFn then mkErrPermDeniedFile fnStr errnum details else mkErrPermDenied errnum details
  else if errnum == 17 then -- EEXIST
    if hasFn then mkErrAlreadyExistsFile fnStr errnum details else mkErrAlreadyExists errnum details
  else if errnum == 21 || errnum == 20 then -- EISDIR / ENOTDIR
    if hasFn then mkErrInappropriateTypeFile fnStr errnum details else mkErrInappropriateType errnum details
  else if errnum == 22 then -- EINVAL
    if hasFn then mkErrInvalidArgFile fnStr errnum details else mkErrInvalidArg errnum details
  else if errnum == 4 then -- EINTR
    let s ← if hasFn then pure fnStr else rt_mk_string (← cstr "")
    mkErrInterrupted s errnum details
  else if errnum == 16 then -- EBUSY
    if hasFn then leanDec fnStr
    mkErrResBusy errnum details
  else if errnum == 28 || errnum == 24 || errnum == 12 then -- ENOSPC / EMFILE / ENOMEM
    if hasFn then mkErrResExhaustedFile fnStr errnum details else mkErrResExhausted errnum details
  else if errnum == 32 then -- EPIPE
    if hasFn then leanDec fnStr
    mkErrResVanished errnum details
  else if errnum == 60 then -- ETIMEDOUT
    if hasFn then leanDec fnStr
    mkErrTimeExpired errnum details
  else if errnum == 45 then -- ENOTSUP
    if hasFn then leanDec fnStr
    mkErrUnsupportedOp errnum details
  else
    if hasFn then leanDec fnStr
    mkErrOther errnum details

private def ioErrno (errnum : UInt32) (fnameObj : UInt64) : BaseIO UInt64 := do
  let optFn ←
    if fnameObj != 0 then do
      leanInc fnameObj
      optSome fnameObj
    else
      pure leanBox0
  let e ← decodeIoError errnum optFn
  if optFn != leanBox0 then leanDec optFn
  ioErr e

@[export lean_io_result_show_error]
def ioResultShowError (r : UInt64) : BaseIO Unit := do
  let errObj ← loadU64 r 8
  leanInc errObj
  let strObj ← rt_io_error_to_string errObj
  let errFp ← loadU64 (← symAddr "__stderrp") 0
  if errFp != 0 && strObj != 0 && !isScalar strObj then
    let prefixC ← cstr "uncaught exception: "
    let _ ← c_fwrite prefixC 1 20 errFp
    let sz ← loadU64 strObj 8
    if sz > 1 then
      let _ ← c_fwrite (strObj + 32) 1 (sz - 1) errFp
    let nl ← cstr "\n"
    let _ ← c_fwrite nl 1 1 errFp
    let _ ← c_fflush errFp
  leanDec strObj

/-! ## 2. Stdio Streams & `IO.FS.Handle` (`FILE*` External Object) -/

@[export darwin_rt_handle_fin]
def handleFin (fp : UInt64) : BaseIO Unit := do
  if fp == 0 then return
  let inFp  ← loadU64 (← symAddr "__stdinp") 0
  let outFp ← loadU64 (← symAddr "__stdoutp") 0
  let errFp ← loadU64 (← symAddr "__stderrp") 0
  if fp != inFp && fp != outFp && fp != errFp then
    let _ ← c_fclose fp
    pure ()

@[export darwin_rt_init_stdio]
def initStdio : BaseIO Unit := do
  let hCls ← rt_register_external_class (← symAddr "darwin_rt_handle_fin") 0
  storeU64 (← symAddr "g_darwin_handle_ext_cls") 0 hCls
  let inH  ← allocExternal hCls (← loadU64 (← symAddr "__stdinp") 0)
  let outH ← allocExternal hCls (← loadU64 (← symAddr "__stdoutp") 0)
  let errH ← allocExternal hCls (← loadU64 (← symAddr "__stderrp") 0)
  let inS  ← rt_stream_of_handle inH
  let outS ← rt_stream_of_handle outH
  let errS ← rt_stream_of_handle errH
  rt_mark_persistent inS
  rt_mark_persistent outS
  rt_mark_persistent errS
  storeU64 (← symAddr "g_darwin_stdin_stream") 0 inS
  storeU64 (← symAddr "g_darwin_stdout_stream") 0 outS
  storeU64 (← symAddr "g_darwin_stderr_stream") 0 errS

@[always_inline] private def ensureIoInit : BaseIO Unit := do
  let _ ← c_pthread_once (← symAddr "g_darwin_io_once") (← symAddr "darwin_rt_init_stdio")
  pure ()

@[export lean_get_stdin]
def getStdin : BaseIO UInt64 := do
  ensureIoInit
  let s ← loadU64 (← symAddr "g_darwin_stdin_stream") 0
  leanInc s
  pure s

@[export lean_get_stdout]
def getStdout : BaseIO UInt64 := do
  ensureIoInit
  let s ← loadU64 (← symAddr "g_darwin_stdout_stream") 0
  leanInc s
  pure s

@[export lean_get_stderr]
def getStderr : BaseIO UInt64 := do
  ensureIoInit
  let s ← loadU64 (← symAddr "g_darwin_stderr_stream") 0
  leanInc s
  pure s

@[export lean_io_prim_handle_mk]
def handleMk (fnObj : UInt64) (mode : UInt8) : BaseIO UInt64 := do
  ensureIoInit
  let modeStr ←
    if mode == 0 then cstr "rb"
    else if mode == 1 then cstr "wb"
    else if mode == 2 then cstr "wbx"
    else if mode == 3 then cstr "r+b"
    else cstr "ab"
  let fp ← c_fopen (fnObj + 32) modeStr
  if fp == 0 then
    return ← ioErrno (← getErrno) fnObj
  let hCls ← loadU64 (← symAddr "g_darwin_handle_ext_cls") 0
  let h ← allocExternal hCls fp
  ioOk h

@[export lean_io_prim_handle_read]
def handleRead (h bytes : UInt64) : BaseIO UInt64 := do
  let fp ← loadU64 h 16
  let ba ← allocByteArray bytes
  if bytes > 0 then
    let n ← c_fread (ba + 24) 1 bytes fp
    if n == 0 && (← c_ferror fp) != 0 then
      let err ← getErrno
      leanDec ba
      return ← ioErrno err 0
    storeU64 ba 8 n
  ioOk ba

@[export lean_io_prim_handle_write]
def handleWrite (h ba : UInt64) : BaseIO UInt64 := do
  let fp ← loadU64 h 16
  let sz ← loadU64 ba 8
  if sz > 0 then
    let n ← c_fwrite (ba + 24) 1 sz fp
    if n < sz then
      return ← ioErrno (← getErrno) 0
  ioOk leanBox0

@[export lean_io_prim_handle_put_str]
def handlePutStr (h s : UInt64) : BaseIO UInt64 := do
  let fp ← loadU64 h 16
  let sz ← loadU64 s 8
  if sz > 1 then
    let n ← c_fwrite (s + 32) 1 (sz - 1) fp
    if n < sz - 1 then
      return ← ioErrno (← getErrno) 0
  ioOk leanBox0

@[export lean_io_prim_handle_get_line]
def handleGetLine (h : UInt64) : BaseIO UInt64 := do
  let fp ← loadU64 h 16
  let ptrSlot ← alloca 16
  storeU64 ptrSlot 0 0
  storeU64 ptrSlot 8 0
  let n ← c_getline ptrSlot (ptrSlot + 8) fp
  let buf ← loadU64 ptrSlot 0
  if ← slt n 0 then
    let isErr := (← c_ferror fp) != 0
    let err ← getErrno
    if buf != 0 then c_free buf
    if isErr then
      return ← ioErrno err 0
    let empty ← rt_mk_string (← cstr "")
    return ← ioOk empty
  let strObj ← rt_mk_string_from_bytes buf n
  if buf != 0 then c_free buf
  ioOk strObj

@[export lean_io_prim_handle_flush]
def handleFlush (h : UInt64) : BaseIO UInt64 := do
  let fp ← loadU64 h 16
  if (← c_fflush fp) != 0 then
    return ← ioErrno (← getErrno) 0
  ioOk leanBox0

@[export lean_io_prim_handle_is_tty]
def handleIsTty (h : UInt64) : BaseIO UInt8 := do
  let fp ← loadU64 h 16
  let fd ← c_fileno fp
  pure (if (← c_isatty fd) != 0 then 1 else 0)

/-! ## 3. POSIX Filesystem, Metadata, Directory Listing, Env, Clock & CSPRNG -/

@[export lean_io_create_dir]
def createDir (p : UInt64) : BaseIO UInt64 := do
  if (← c_mkdir (p + 32) 0o777) != 0 then
    return ← ioErrno (← getErrno) p
  ioOk leanBox0

@[export lean_io_remove_dir]
def removeDir (p : UInt64) : BaseIO UInt64 := do
  if (← c_rmdir (p + 32)) != 0 then
    return ← ioErrno (← getErrno) p
  ioOk leanBox0

@[export lean_io_remove_file]
def removeFile (p : UInt64) : BaseIO UInt64 := do
  if (← c_unlink (p + 32)) != 0 then
    return ← ioErrno (← getErrno) p
  ioOk leanBox0

@[export lean_io_rename]
def renameFile (oldP newP : UInt64) : BaseIO UInt64 := do
  if (← c_rename (oldP + 32) (newP + 32)) != 0 then
    return ← ioErrno (← getErrno) oldP
  ioOk leanBox0

/-- Pack a Darwin ARM64 144-byte `struct stat` into `IO.FS.Metadata`.
    Verified offsets: `st_mode@4(u16)`, `st_nlink@6(u16)`, `st_atimespec@32`, `st_mtimespec@48`, `st_size@96`. -/
private def packMetadata (stBuf : UInt64) : BaseIO UInt64 := do
  let mode ← loadU16 stBuf 4
  let nlink := (← loadU16 stBuf 6).toUInt64
  let aSec ← int64ToLeanInt (← loadU64 stBuf 32)
  let aNsec := (← loadU64 stBuf 40).toUInt32
  let mSec ← int64ToLeanInt (← loadU64 stBuf 48)
  let mNsec := (← loadU64 stBuf 56).toUInt32
  let byteSz ← loadU64 stBuf 96
  -- `IO.FS.SystemTime`: ctor 0, 1 obj (`sec`), 4B scalar (`nsec`) => 8 + 8 + 4 = 20B (alloc 24B)
  let accObj ← rt_alloc_object 24
  storeU32 accObj 0 1; storeU16 accObj 4 0; storeU8 accObj 6 1; storeU8 accObj 7 0
  storeU64 accObj 8 aSec
  storeU32 accObj 16 aNsec
  let modObj ← rt_alloc_object 24
  storeU32 modObj 0 1; storeU16 modObj 4 0; storeU8 modObj 6 1; storeU8 modObj 7 0
  storeU64 modObj 8 mSec
  storeU32 modObj 16 mNsec
  -- `IO.FS.FileType`: 0=dir, 1=file, 2=symlink, 3=other
  let fmt := mode &&& 0o170000
  let ftype : UInt8 :=
    if fmt == 0o040000 then 0
    else if fmt == 0o100000 then 1
    else if fmt == 0o120000 then 2
    else 3
  -- `IO.FS.Metadata`: ctor 0, 2 objs (accessed@8, modified@16), scalars: byteSize@24(u64), numLinks@32(u64), type@40(u8)
  let metaObj ← rt_alloc_object 48
  storeU32 metaObj 0 1; storeU16 metaObj 4 0; storeU8 metaObj 6 2; storeU8 metaObj 7 0
  storeU64 metaObj 8 accObj
  storeU64 metaObj 16 modObj
  storeU64 metaObj 24 byteSz
  storeU64 metaObj 32 nlink
  storeU8  metaObj 40 ftype
  ioOk metaObj

@[export lean_io_metadata]
def ioMetadata (p : UInt64) : BaseIO UInt64 := do
  let stBuf ← alloca 144
  if (← c_stat (p + 32) stBuf) != 0 then
    return ← ioErrno (← getErrno) p
  packMetadata stBuf

@[export lean_io_symlink_metadata]
def ioSymlinkMetadata (p : UInt64) : BaseIO UInt64 := do
  let stBuf ← alloca 144
  if (← c_lstat (p + 32) stBuf) != 0 then
    return ← ioErrno (← getErrno) p
  packMetadata stBuf

private partial def readDirLoop (dirp rootPath arr : UInt64) : BaseIO UInt64 := do
  setErrno 0
  let ent ← c_readdir dirp
  if ent == 0 then
    let err ← getErrno
    let _ ← c_closedir dirp
    if err != 0 then
      leanDec arr
      return ← ioErrno err rootPath
    return ← ioOk arr
  -- Darwin ARM64 `struct dirent`: `d_namlen @ 18 (u16)`, `d_name @ 21`
  let namePtr := ent + 21
  let nlen := (← loadU16 ent 18).toUInt64
  let b0 ← loadU8 namePtr 0
  let isDot := nlen == 1 && b0 == 46 -- "."
  let isDotDot := nlen == 2 && b0 == 46 && (← loadU8 namePtr 1) == 46 -- ".."
  if isDot || isDotDot then
    readDirLoop dirp rootPath arr
  else
    let nameStr ← rt_mk_string_from_bytes namePtr nlen
    leanInc rootPath
    let dirEnt ← allocCtor2 0 rootPath nameStr
    let arr' ← rt_array_push arr dirEnt
    readDirLoop dirp rootPath arr'

@[export lean_io_read_dir]
def ioReadDir (p : UInt64) : BaseIO UInt64 := do
  let dirp ← c_opendir (p + 32)
  if dirp == 0 then
    return ← ioErrno (← getErrno) p
  let arr ← rt_mk_array leanBox0 leanBox0
  readDirLoop dirp p arr

@[export lean_io_getenv]
def ioGetenv (var : UInt64) : BaseIO UInt64 := do
  let val ← c_getenv (var + 32)
  if val == 0 then
    pure leanBox0
  else
    let s ← rt_mk_string val
    optSome s

@[export lean_get_current_time]
def getCurrentTime : BaseIO UInt64 := do
  let ts ← alloca 16
  if (← c_clock_gettime 0 ts) != 0 then -- CLOCK_REALTIME = 0
    return ← ioErrno (← getErrno) 0
  let secObj ← int64ToLeanInt (← loadU64 ts 0)
  let nsecObj ← int64ToLeanInt (← loadU64 ts 8)
  -- `Std.Time.Timestamp` wraps `Std.Time.Duration` (ctor 0, 2 `Int` fields: `second`, `nano`)
  let dur ← allocCtor2 0 secObj nsecObj
  ioOk dur

@[export lean_io_get_random_bytes]
def ioGetRandomBytes (nBytes : UInt64) : BaseIO UInt64 := do
  let ba ← allocByteArray nBytes
  if nBytes > 0 then
    c_arc4random_buf (ba + 24) nBytes
  storeU64 ba 8 nBytes
  ioOk ba

end LeanNativeObjC.DarwinRt.PosixIO
