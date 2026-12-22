#import "LNAppleHost.h"
#import <CoreImage/CoreImage.h>

/* Built-in capability IDs matching ln/LN/Core/Cap.lean */
static const uint64_t kLNCapOpenUrl = 0x0101ULL;

static NSString *LNNSString(LNStr s) {
    if (!s.data || s.len == 0) return @"";
    NSString *res = [[NSString alloc] initWithBytes:s.data length:s.len encoding:NSUTF8StringEncoding];
    return res ?: @"";
}

static UIFont *LNFontForTextStyle(LNTextStyle style, BOOL mono) {
    UIFontTextStyle uiStyle = UIFontTextStyleBody;
    BOOL bold = NO;
    switch (style) {
        case LN_TEXT_TITLE:       uiStyle = UIFontTextStyleTitle2; bold = YES; break;
        case LN_TEXT_BODY:        uiStyle = UIFontTextStyleBody; break;
        case LN_TEXT_CAPTION:     uiStyle = UIFontTextStyleCaption1; break;
        case LN_TEXT_LARGE_TITLE: uiStyle = UIFontTextStyleLargeTitle; bold = YES; break;
        case LN_TEXT_TITLE3:      uiStyle = UIFontTextStyleTitle3; break;
        case LN_TEXT_HEADLINE:    uiStyle = UIFontTextStyleHeadline; break;
        case LN_TEXT_SUBHEADLINE: uiStyle = UIFontTextStyleSubheadline; break;
        case LN_TEXT_CALLOUT:     uiStyle = UIFontTextStyleCallout; break;
        case LN_TEXT_FOOTNOTE:    uiStyle = UIFontTextStyleFootnote; break;
        case LN_TEXT_CAPTION2:    uiStyle = UIFontTextStyleCaption2; break;
        default:                  uiStyle = UIFontTextStyleBody; break;
    }
    UIFont *base = [UIFont preferredFontForTextStyle:uiStyle];
    if (mono) {
        return [UIFont monospacedSystemFontOfSize:base.pointSize
                                           weight:(bold ? UIFontWeightBold : UIFontWeightRegular)];
    }
    if (bold) {
        UIFontDescriptor *desc = [base.fontDescriptor fontDescriptorWithSymbolicTraits:UIFontDescriptorTraitBold];
        if (desc) return [UIFont fontWithDescriptor:desc size:base.pointSize];
    }
    return base;
}

static UIColor *LNColorForTone(LNTone tone, UIColor *fallback) {
    switch (tone) {
        case LN_TONE_SECONDARY: return [UIColor secondaryLabelColor];
        case LN_TONE_TINT:      return [UIColor tintColor];
        case LN_TONE_POSITIVE:  return [UIColor systemGreenColor];
        case LN_TONE_NEGATIVE:  return [UIColor systemRedColor];
        case LN_TONE_WARNING:   return [UIColor systemOrangeColor];
        case LN_TONE_STANDARD:
        default:                return fallback;
    }
}

@class LNHostNode;

@interface LNAppleHost () <UITextFieldDelegate, UITextViewDelegate>
- (void)emitNode:(LNHostNode *)hnode slot:(uint64_t)slot body:(const uint8_t *)body length:(size_t)len;
- (void)emitNode:(LNHostNode *)hnode slot:(uint64_t)slot stringValue:(NSString *)str;
- (void)emitNode:(LNHostNode *)hnode slot:(uint64_t)slot boolValue:(BOOL)val;
- (void)emitNode:(LNHostNode *)hnode slot:(uint64_t)slot natValue:(uint64_t)val;
- (void)openExternalURLString:(NSString *)urlStr completion:(void (^ _Nullable)(BOOL opened))completion;
- (void)presentShareText:(NSString *)text isFile:(BOOL)isFile fromView:(UIView *)source;
@end

/**
 * Mirrors one node of the live `Wire UI` tree alongside its native UIKit views.
 */
@interface LNHostNode : NSObject
@property (nonatomic, weak, nullable) LNAppleHost *host;
@property (nonatomic, weak, nullable) LNHostNode *parent;
@property (nonatomic, assign) LNNode *wire; /* non-owning pointer into host.wireRoot */
@property (nonatomic, strong) UIView *view;
@property (nonatomic, strong, nullable) UIStackView *childrenStack;
@property (nonatomic, strong) NSMutableArray<LNHostNode *> *children;

/* Kind-specific subviews updated in place by updateProps / updateSlots / updateDecor */
@property (nonatomic, strong, nullable) UILabel *primaryLabel;
@property (nonatomic, strong, nullable) UILabel *secondaryLabel;
@property (nonatomic, strong, nullable) UILabel *footerLabel;
@property (nonatomic, strong, nullable) UIButton *button;
@property (nonatomic, strong, nullable) UITextField *textField;
@property (nonatomic, strong, nullable) UITextView *textView;
@property (nonatomic, strong, nullable) UISwitch *toggleSwitch;
@property (nonatomic, strong, nullable) UISegmentedControl *segmented;
@property (nonatomic, strong, nullable) UIStepper *stepper;
@property (nonatomic, strong, nullable) UIImageView *imageView;
@property (nonatomic, strong, nullable) UIRefreshControl *refreshControl;
@property (nonatomic, assign) BOOL suppressControlEvents;

- (void)syncPropsAndDecor;
- (void)syncSlots;
@end

@implementation LNHostNode

- (instancetype)initWithHost:(LNAppleHost *)host wire:(LNNode *)wire {
    self = [super init];
    if (self) {
        _host = host;
        _wire = wire;
        _children = [NSMutableArray array];
        [self buildView];
        [self syncPropsAndDecor];
        [self syncSlots];
    }
    return self;
}

- (void)buildView {
    LNNode *n = self.wire;
    switch (n->kind) {
        case LN_KIND_TEXT: {
            UILabel *lbl = [[UILabel alloc] init];
            lbl.numberOfLines = 0;
            lbl.translatesAutoresizingMaskIntoConstraints = NO;
            self.primaryLabel = lbl;
            self.view = lbl;
            break;
        }
        case LN_KIND_COL:
        case LN_KIND_ROW:
        case LN_KIND_TOOLBAR: {
            UIStackView *sv = [[UIStackView alloc] init];
            sv.axis = (n->kind == LN_KIND_COL) ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
            sv.spacing = (n->kind == LN_KIND_COL) ? 8.0 : 12.0;
            sv.alignment = (n->kind == LN_KIND_COL) ? UIStackViewAlignmentFill : UIStackViewAlignmentCenter;
            sv.distribution = UIStackViewDistributionFill;
            sv.translatesAutoresizingMaskIntoConstraints = NO;
            self.childrenStack = sv;
            self.view = sv;
            break;
        }
        case LN_KIND_BUTTON: {
            UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
            btn.translatesAutoresizingMaskIntoConstraints = NO;
            [btn setContentCompressionResistancePriority:UILayoutPriorityRequired
                                                 forAxis:UILayoutConstraintAxisHorizontal];
            [btn addTarget:self action:@selector(onButtonTap) forControlEvents:UIControlEventTouchUpInside];
            self.button = btn;
            self.view = btn;
            break;
        }
        case LN_KIND_FIELD: {
            UITextField *tf = [[UITextField alloc] init];
            tf.borderStyle = UITextBorderStyleRoundedRect;
            tf.autocorrectionType = UITextAutocorrectionTypeNo;
            tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
            tf.spellCheckingType = UITextSpellCheckingTypeNo;
            tf.smartQuotesType = UITextSmartQuotesTypeNo;
            tf.smartDashesType = UITextSmartDashesTypeNo;
            tf.returnKeyType = UIReturnKeyDone;
            tf.delegate = self.host;
            tf.translatesAutoresizingMaskIntoConstraints = NO;
            [tf addTarget:self action:@selector(onTextFieldChanged:) forControlEvents:UIControlEventEditingChanged];
            self.textField = tf;
            self.view = tf;
            break;
        }
        case LN_KIND_INPUT: {
            UIStackView *row = [[UIStackView alloc] init];
            row.axis = (n->props.input.kind == LN_INPUT_MULTILINE || n->props.input.kind == LN_INPUT_LETTER)
                           ? UILayoutConstraintAxisVertical
                           : UILayoutConstraintAxisHorizontal;
            row.spacing = 12.0;
            row.alignment = (row.axis == UILayoutConstraintAxisHorizontal)
                                ? UIStackViewAlignmentCenter
                                : UIStackViewAlignmentFill;
            row.translatesAutoresizingMaskIntoConstraints = NO;

            UILabel *lbl = [[UILabel alloc] init];
            lbl.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            [lbl setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            [lbl setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            self.primaryLabel = lbl;
            [row addArrangedSubview:lbl];

            if (n->props.input.kind == LN_INPUT_MULTILINE || n->props.input.kind == LN_INPUT_LETTER) {
                UITextView *tv = [[UITextView alloc] init];
                tv.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
                tv.scrollEnabled = NO;
                tv.backgroundColor = [UIColor tertiarySystemFillColor];
                tv.layer.cornerRadius = 8.0;
                tv.delegate = self.host;
                [tv.heightAnchor constraintGreaterThanOrEqualToConstant:72.0].active = YES;
                self.textView = tv;
                [row addArrangedSubview:tv];
            } else {
                UITextField *tf = [[UITextField alloc] init];
                tf.borderStyle = UITextBorderStyleNone;
                tf.clearButtonMode = UITextFieldViewModeWhileEditing;
                tf.autocorrectionType = UITextAutocorrectionTypeNo;
                tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
                tf.spellCheckingType = UITextSpellCheckingTypeNo;
                tf.smartQuotesType = UITextSmartQuotesTypeNo;
                tf.smartDashesType = UITextSmartDashesTypeNo;
                tf.returnKeyType = UIReturnKeyDone;
                tf.textAlignment = NSTextAlignmentRight;
                tf.delegate = self.host;
                [tf addTarget:self action:@selector(onTextFieldChanged:) forControlEvents:UIControlEventEditingChanged];
                [tf.heightAnchor constraintGreaterThanOrEqualToConstant:36.0].active = YES;
                self.textField = tf;
                [row addArrangedSubview:tf];
            }
            self.view = row;
            break;
        }
        case LN_KIND_TOGGLE: {
            UIStackView *row = [[UIStackView alloc] init];
            row.axis = UILayoutConstraintAxisHorizontal;
            row.spacing = 12.0;
            row.alignment = UIStackViewAlignmentCenter;
            UILabel *lbl = [[UILabel alloc] init];
            lbl.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            UISwitch *sw = [[UISwitch alloc] init];
            [sw addTarget:self action:@selector(onToggleChanged:) forControlEvents:UIControlEventValueChanged];
            [row addArrangedSubview:lbl];
            [row addArrangedSubview:sw];
            self.primaryLabel = lbl;
            self.toggleSwitch = sw;
            self.view = row;
            break;
        }
        case LN_KIND_DIVIDER: {
            UIView *line = [[UIView alloc] init];
            line.backgroundColor = [UIColor separatorColor];
            line.translatesAutoresizingMaskIntoConstraints = NO;
            [line.heightAnchor constraintEqualToConstant:(1.0 / [UIScreen mainScreen].scale)].active = YES;
            self.view = line;
            break;
        }
        case LN_KIND_SPACER: {
            UIView *sp = [[UIView alloc] init];
            sp.translatesAutoresizingMaskIntoConstraints = NO;
            [sp setContentHuggingPriority:1 forAxis:UILayoutConstraintAxisHorizontal];
            [sp setContentHuggingPriority:1 forAxis:UILayoutConstraintAxisVertical];
            [sp setContentCompressionResistancePriority:1 forAxis:UILayoutConstraintAxisHorizontal];
            [sp setContentCompressionResistancePriority:1 forAxis:UILayoutConstraintAxisVertical];
            self.view = sp;
            break;
        }
        case LN_KIND_LIST: {
            UIStackView *sv = [[UIStackView alloc] init];
            sv.axis = UILayoutConstraintAxisVertical;
            sv.spacing = 20.0;
            sv.alignment = UIStackViewAlignmentFill;
            sv.translatesAutoresizingMaskIntoConstraints = NO;
            self.childrenStack = sv;
            self.view = sv;
            break;
        }
        case LN_KIND_SECTION: {
            UIStackView *outer = [[UIStackView alloc] init];
            outer.axis = UILayoutConstraintAxisVertical;
            outer.spacing = 6.0;
            outer.alignment = UIStackViewAlignmentFill;
            outer.translatesAutoresizingMaskIntoConstraints = NO;

            UILabel *header = [[UILabel alloc] init];
            header.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
            header.textColor = [UIColor secondaryLabelColor];
            header.numberOfLines = 0;
            self.primaryLabel = header;
            [outer addArrangedSubview:header];

            UIView *card = [[UIView alloc] init];
            card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
            card.layer.cornerRadius = 10.0;
            card.translatesAutoresizingMaskIntoConstraints = NO;

            UIStackView *rows = [[UIStackView alloc] init];
            rows.axis = UILayoutConstraintAxisVertical;
            rows.spacing = 12.0;
            rows.alignment = UIStackViewAlignmentFill;
            rows.translatesAutoresizingMaskIntoConstraints = NO;
            [card addSubview:rows];
            [NSLayoutConstraint activateConstraints:@[
                [rows.topAnchor constraintEqualToAnchor:card.topAnchor constant:12.0],
                [rows.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-12.0],
                [rows.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16.0],
                [rows.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16.0],
            ]];
            [outer addArrangedSubview:card];

            UILabel *footer = [[UILabel alloc] init];
            footer.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
            footer.textColor = [UIColor secondaryLabelColor];
            footer.numberOfLines = 0;
            self.footerLabel = footer;
            [outer addArrangedSubview:footer];

            self.childrenStack = rows;
            self.view = outer;
            break;
        }
        case LN_KIND_LABELED: {
            UIStackView *row = [[UIStackView alloc] init];
            row.axis = UILayoutConstraintAxisHorizontal;
            row.spacing = 12.0;
            row.alignment = UIStackViewAlignmentCenter;
            UILabel *lbl = [[UILabel alloc] init];
            lbl.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            [lbl setContentHuggingPriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
            UILabel *val = [[UILabel alloc] init];
            val.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            val.textColor = [UIColor secondaryLabelColor];
            val.textAlignment = NSTextAlignmentRight;
            val.numberOfLines = 0;
            [row addArrangedSubview:lbl];
            [row addArrangedSubview:val];
            self.primaryLabel = lbl;
            self.secondaryLabel = val;
            self.view = row;
            break;
        }
        case LN_KIND_SCREEN:
        case LN_KIND_SHEET: {
            UIScrollView *scroll = [[UIScrollView alloc] init];
            scroll.backgroundColor = [UIColor systemGroupedBackgroundColor];
            scroll.alwaysBounceVertical = YES;
            scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
            scroll.translatesAutoresizingMaskIntoConstraints = NO;

            UIStackView *content = [[UIStackView alloc] init];
            content.axis = UILayoutConstraintAxisVertical;
            content.spacing = 16.0;
            content.alignment = UIStackViewAlignmentFill;
            content.translatesAutoresizingMaskIntoConstraints = NO;
            [scroll addSubview:content];
            [NSLayoutConstraint activateConstraints:@[
                [content.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:16.0],
                [content.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24.0],
                [content.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:16.0],
                [content.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-16.0],
                [content.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-32.0],
            ]];

            self.childrenStack = content;
            self.view = scroll;
            break;
        }
        case LN_KIND_TABS: {
            UIStackView *outer = [[UIStackView alloc] init];
            outer.axis = UILayoutConstraintAxisVertical;
            outer.spacing = 12.0;
            UISegmentedControl *seg = [[UISegmentedControl alloc] init];
            [seg addTarget:self action:@selector(onSegmentedChanged:) forControlEvents:UIControlEventValueChanged];
            UIStackView *body = [[UIStackView alloc] init];
            body.axis = UILayoutConstraintAxisVertical;
            body.spacing = 12.0;
            [outer addArrangedSubview:seg];
            [outer addArrangedSubview:body];
            self.segmented = seg;
            self.childrenStack = body;
            self.view = outer;
            break;
        }
        case LN_KIND_SPLIT: {
            UIStackView *sv = [[UIStackView alloc] init];
            sv.axis = UILayoutConstraintAxisHorizontal;
            sv.spacing = 1.0;
            sv.distribution = UIStackViewDistributionFillEqually;
            self.childrenStack = sv;
            self.view = sv;
            break;
        }
        case LN_KIND_ALERT: {
            UIStackView *box = [[UIStackView alloc] init];
            box.axis = UILayoutConstraintAxisVertical;
            box.spacing = 8.0;
            box.layoutMargins = UIEdgeInsetsMake(16, 16, 16, 16);
            box.layoutMarginsRelativeArrangement = YES;
            box.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
            box.layer.cornerRadius = 12.0;
            UILabel *title = [[UILabel alloc] init];
            title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
            title.numberOfLines = 0;
            UILabel *msg = [[UILabel alloc] init];
            msg.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            msg.numberOfLines = 0;
            UIStackView *btns = [[UIStackView alloc] init];
            btns.axis = UILayoutConstraintAxisHorizontal;
            btns.spacing = 12.0;
            [box addArrangedSubview:title];
            [box addArrangedSubview:msg];
            [box addArrangedSubview:btns];
            self.primaryLabel = title;
            self.secondaryLabel = msg;
            self.childrenStack = btns;
            self.view = box;
            break;
        }
        case LN_KIND_PICKER: {
            UIStackView *row = [[UIStackView alloc] init];
            row.axis = UILayoutConstraintAxisHorizontal;
            row.spacing = 12.0;
            row.alignment = UIStackViewAlignmentCenter;
            UILabel *lbl = [[UILabel alloc] init];
            lbl.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            UISegmentedControl *seg = [[UISegmentedControl alloc] init];
            [seg addTarget:self action:@selector(onSegmentedChanged:) forControlEvents:UIControlEventValueChanged];
            [row addArrangedSubview:lbl];
            [row addArrangedSubview:seg];
            self.primaryLabel = lbl;
            self.segmented = seg;
            self.view = row;
            break;
        }
        case LN_KIND_PROGRESS: {
            UIStackView *row = [[UIStackView alloc] init];
            row.axis = UILayoutConstraintAxisHorizontal;
            row.spacing = 8.0;
            row.alignment = UIStackViewAlignmentCenter;
            UIActivityIndicatorView *spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
            [spin startAnimating];
            UILabel *lbl = [[UILabel alloc] init];
            lbl.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            [row addArrangedSubview:spin];
            [row addArrangedSubview:lbl];
            self.primaryLabel = lbl;
            self.view = row;
            break;
        }
        case LN_KIND_ICON:
        case LN_KIND_QR: {
            UIImageView *iv = [[UIImageView alloc] init];
            iv.contentMode = UIViewContentModeScaleAspectFit;
            iv.translatesAutoresizingMaskIntoConstraints = NO;
            if (n->kind == LN_KIND_QR) {
                [iv.widthAnchor constraintEqualToConstant:180.0].active = YES;
                [iv.heightAnchor constraintEqualToConstant:180.0].active = YES;
            }
            self.imageView = iv;
            self.view = iv;
            break;
        }
        case LN_KIND_SHARE:
        case LN_KIND_LINK: {
            UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
            [btn addTarget:self action:@selector(onButtonTap) forControlEvents:UIControlEventTouchUpInside];
            self.button = btn;
            self.view = btn;
            break;
        }
        case LN_KIND_PAGE:
        case LN_KIND_DOCUMENT: {
            UILabel *lbl = [[UILabel alloc] init];
            lbl.numberOfLines = 0;
            lbl.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            self.primaryLabel = lbl;
            self.view = lbl;
            break;
        }
        case LN_KIND_EMPTY: {
            UIStackView *sv = [[UIStackView alloc] init];
            sv.axis = UILayoutConstraintAxisVertical;
            sv.spacing = 8.0;
            sv.alignment = UIStackViewAlignmentCenter;
            UIImageView *iv = [[UIImageView alloc] init];
            UILabel *title = [[UILabel alloc] init];
            title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
            UILabel *msg = [[UILabel alloc] init];
            msg.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
            msg.textColor = [UIColor secondaryLabelColor];
            msg.numberOfLines = 0;
            msg.textAlignment = NSTextAlignmentCenter;
            UIStackView *actions = [[UIStackView alloc] init];
            actions.axis = UILayoutConstraintAxisHorizontal;
            actions.spacing = 12.0;
            [sv addArrangedSubview:iv];
            [sv addArrangedSubview:title];
            [sv addArrangedSubview:msg];
            [sv addArrangedSubview:actions];
            self.imageView = iv;
            self.primaryLabel = title;
            self.secondaryLabel = msg;
            self.childrenStack = actions;
            self.view = sv;
            break;
        }
        case LN_KIND_DISCLOSURE: {
            UIStackView *outer = [[UIStackView alloc] init];
            outer.axis = UILayoutConstraintAxisVertical;
            outer.spacing = 8.0;
            UIButton *btn = [UIButton buttonWithType:UIButtonTypeSystem];
            btn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
            [btn addTarget:self action:@selector(onDisclosureTap) forControlEvents:UIControlEventTouchUpInside];
            UIStackView *body = [[UIStackView alloc] init];
            body.axis = UILayoutConstraintAxisVertical;
            body.spacing = 8.0;
            [outer addArrangedSubview:btn];
            [outer addArrangedSubview:body];
            self.button = btn;
            self.childrenStack = body;
            self.view = outer;
            break;
        }
        case LN_KIND_STEPPER: {
            UIStackView *row = [[UIStackView alloc] init];
            row.axis = UILayoutConstraintAxisHorizontal;
            row.spacing = 12.0;
            row.alignment = UIStackViewAlignmentCenter;
            UILabel *lbl = [[UILabel alloc] init];
            lbl.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            UILabel *val = [[UILabel alloc] init];
            val.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            val.textColor = [UIColor secondaryLabelColor];
            UIStepper *st = [[UIStepper alloc] init];
            [st addTarget:self action:@selector(onStepperChanged:) forControlEvents:UIControlEventValueChanged];
            [row addArrangedSubview:lbl];
            [row addArrangedSubview:val];
            [row addArrangedSubview:st];
            self.primaryLabel = lbl;
            self.secondaryLabel = val;
            self.stepper = st;
            self.view = row;
            break;
        }
        default: {
            self.view = [[UIView alloc] init];
            break;
        }
    }
}

- (void)syncPropsAndDecor {
    LNNode *n = self.wire;
    NSString *ident = n->has_id ? LNNSString(n->id) : nil;
    self.suppressControlEvents = YES;

    switch (n->kind) {
        case LN_KIND_TEXT: {
            self.primaryLabel.text = LNNSString(n->props.text.s);
            self.primaryLabel.font = LNFontForTextStyle(n->props.text.style, n->decor.mono);
            self.primaryLabel.textColor = LNColorForTone(n->decor.tone, [UIColor labelColor]);
            self.primaryLabel.textAlignment = n->decor.centered ? NSTextAlignmentCenter : NSTextAlignmentNatural;
            self.primaryLabel.accessibilityIdentifier = ident;
            break;
        }
        case LN_KIND_BUTTON: {
            NSString *title = LNNSString(n->props.button.label);
            UIButtonConfiguration *cfg = nil;
            switch (n->props.button.role) {
                case LN_BTN_PRIMARY:
                    cfg = [UIButtonConfiguration filledButtonConfiguration];
                    break;
                case LN_BTN_SECONDARY:
                    cfg = [UIButtonConfiguration tintedButtonConfiguration];
                    break;
                case LN_BTN_DESTRUCTIVE:
                    cfg = [UIButtonConfiguration plainButtonConfiguration];
                    cfg.baseForegroundColor = [UIColor systemRedColor];
                    break;
                case LN_BTN_PLAIN:
                case LN_BTN_CANCEL:
                default:
                    cfg = [UIButtonConfiguration plainButtonConfiguration];
                    break;
            }
            cfg.title = title;
            if (n->decor.symbol.len > 0) {
                cfg.image = [UIImage systemImageNamed:LNNSString(n->decor.symbol)];
                cfg.imagePadding = 6.0;
            }
            if (n->decor.tone != LN_TONE_STANDARD) {
                UIColor *c = LNColorForTone(n->decor.tone, [UIColor tintColor]);
                if (n->props.button.role == LN_BTN_PRIMARY) cfg.baseBackgroundColor = c;
                else cfg.baseForegroundColor = c;
            }
            self.button.configuration = cfg;
            self.button.accessibilityIdentifier = ident;
            self.button.accessibilityLabel = title;
            break;
        }
        case LN_KIND_FIELD: {
            self.textField.placeholder = LNNSString(n->props.field.placeholder);
            NSString *val = LNNSString(n->props.field.value);
            if (![self.textField.text isEqualToString:val]) {
                self.textField.text = val;
            }
            self.textField.accessibilityIdentifier = ident;
            self.textField.accessibilityLabel = self.textField.placeholder;
            break;
        }
        case LN_KIND_INPUT: {
            NSString *lbl = LNNSString(n->props.input.label);
            NSString *ph = LNNSString(n->props.input.placeholder);
            NSString *val = LNNSString(n->props.input.value);
            self.primaryLabel.text = lbl;
            self.primaryLabel.hidden = (lbl.length == 0);
            if (self.textField) {
                self.textField.placeholder = ph;
                if (![self.textField.text isEqualToString:val]) {
                    self.textField.text = val;
                }
                self.textField.secureTextEntry = (n->props.input.kind == LN_INPUT_SECURE);
                switch (n->props.input.kind) {
                    case LN_INPUT_NUMBER:  self.textField.keyboardType = UIKeyboardTypeNumberPad; break;
                    case LN_INPUT_DECIMAL: self.textField.keyboardType = UIKeyboardTypeDecimalPad; break;
                    case LN_INPUT_EMAIL:   self.textField.keyboardType = UIKeyboardTypeEmailAddress; break;
                    default:               self.textField.keyboardType = UIKeyboardTypeDefault; break;
                }
                self.textField.accessibilityIdentifier = ident;
                self.textField.accessibilityLabel = (lbl.length > 0) ? lbl : ph;
            } else if (self.textView) {
                if (![self.textView.text isEqualToString:val]) {
                    self.textView.text = val;
                }
                self.textView.accessibilityIdentifier = ident;
                self.textView.accessibilityLabel = (lbl.length > 0) ? lbl : ph;
            }
            break;
        }
        case LN_KIND_TOGGLE: {
            NSString *lbl = LNNSString(n->props.toggle.label);
            self.primaryLabel.text = lbl;
            if (self.toggleSwitch.isOn != n->props.toggle.on) {
                self.toggleSwitch.on = n->props.toggle.on;
            }
            self.toggleSwitch.accessibilityIdentifier = ident;
            self.toggleSwitch.accessibilityLabel = lbl;
            break;
        }
        case LN_KIND_SECTION: {
            NSString *hdr = LNNSString(n->props.section.header);
            NSString *ftr = LNNSString(n->props.section.footer);
            self.primaryLabel.text = hdr.uppercaseString;
            self.primaryLabel.hidden = (hdr.length == 0);
            self.footerLabel.text = ftr;
            self.footerLabel.hidden = (ftr.length == 0);
            break;
        }
        case LN_KIND_LABELED: {
            NSString *lbl = LNNSString(n->props.labeled.label);
            NSString *val = LNNSString(n->props.labeled.value);
            self.primaryLabel.text = lbl;
            self.secondaryLabel.text = val;
            self.secondaryLabel.textColor = LNColorForTone(n->decor.tone, [UIColor secondaryLabelColor]);
            self.secondaryLabel.accessibilityIdentifier = ident;
            break;
        }
        case LN_KIND_SCREEN: {
            UIViewController *vc = self.host.rootViewController.topViewController;
            if (vc) {
                vc.navigationItem.title = LNNSString(n->props.screen.title);
                self.host.rootViewController.navigationBar.prefersLargeTitles = n->props.screen.large_title;
            }
            break;
        }
        case LN_KIND_SHEET: {
            self.view.accessibilityIdentifier = ident;
            break;
        }
        case LN_KIND_TABS: {
            [self.segmented removeAllSegments];
            for (size_t i = 0; i < n->props.tabs.labels.count; i++) {
                [self.segmented insertSegmentWithTitle:LNNSString(n->props.tabs.labels.items[i])
                                               atIndex:(NSUInteger)i
                                              animated:NO];
            }
            if (n->props.tabs.selected < n->props.tabs.labels.count) {
                self.segmented.selectedSegmentIndex = (NSInteger)n->props.tabs.selected;
            }
            self.segmented.accessibilityIdentifier = ident;
            break;
        }
        case LN_KIND_ALERT: {
            self.primaryLabel.text = LNNSString(n->props.alert.title);
            self.secondaryLabel.text = LNNSString(n->props.alert.message);
            self.view.accessibilityIdentifier = ident;
            break;
        }
        case LN_KIND_PICKER: {
            self.primaryLabel.text = LNNSString(n->props.picker.label);
            [self.segmented removeAllSegments];
            for (size_t i = 0; i < n->props.picker.options.count; i++) {
                [self.segmented insertSegmentWithTitle:LNNSString(n->props.picker.options.items[i])
                                               atIndex:(NSUInteger)i
                                              animated:NO];
            }
            if (n->props.picker.selected < n->props.picker.options.count) {
                self.segmented.selectedSegmentIndex = (NSInteger)n->props.picker.selected;
            }
            self.segmented.accessibilityIdentifier = ident;
            break;
        }
        case LN_KIND_PROGRESS: {
            self.primaryLabel.text = LNNSString(n->props.progress.label);
            self.view.accessibilityIdentifier = ident;
            break;
        }
        case LN_KIND_ICON: {
            self.imageView.image = [UIImage systemImageNamed:LNNSString(n->props.icon.name)];
            self.imageView.tintColor = LNColorForTone(n->decor.tone, [UIColor labelColor]);
            self.imageView.accessibilityIdentifier = ident;
            break;
        }
        case LN_KIND_QR: {
            NSData *data = [LNNSString(n->props.qr.text) dataUsingEncoding:NSUTF8StringEncoding];
            CIFilter *filter = [CIFilter filterWithName:@"CIQRCodeGenerator"];
            [filter setValue:data forKey:@"inputMessage"];
            CIImage *ci = filter.outputImage;
            if (ci) {
                CIImage *scaled = [ci imageByApplyingTransform:CGAffineTransformMakeScale(6.0, 6.0)];
                self.imageView.image = [UIImage imageWithCIImage:scaled];
            }
            self.imageView.accessibilityIdentifier = ident;
            break;
        }
        case LN_KIND_SHARE: {
            [self.button setTitle:LNNSString(n->props.share.label) forState:UIControlStateNormal];
            self.button.accessibilityIdentifier = ident;
            break;
        }
        case LN_KIND_LINK: {
            [self.button setTitle:LNNSString(n->props.link.label) forState:UIControlStateNormal];
            self.button.accessibilityIdentifier = ident;
            break;
        }
        case LN_KIND_PAGE: {
            self.primaryLabel.text = LNNSString(n->props.page.path);
            self.primaryLabel.accessibilityIdentifier = ident;
            break;
        }
        case LN_KIND_DOCUMENT: {
            self.primaryLabel.text = LNNSString(n->props.document.doc);
            self.primaryLabel.accessibilityIdentifier = ident;
            break;
        }
        case LN_KIND_EMPTY: {
            self.imageView.image = [UIImage systemImageNamed:LNNSString(n->props.empty.icon)];
            self.primaryLabel.text = LNNSString(n->props.empty.title);
            self.secondaryLabel.text = LNNSString(n->props.empty.message);
            self.view.accessibilityIdentifier = ident;
            break;
        }
        case LN_KIND_DISCLOSURE: {
            NSString *prefix = n->props.disclosure.expanded ? @"▾ " : @"▸ ";
            [self.button setTitle:[prefix stringByAppendingString:LNNSString(n->props.disclosure.title)]
                         forState:UIControlStateNormal];
            self.childrenStack.hidden = !n->props.disclosure.expanded;
            self.button.accessibilityIdentifier = ident;
            break;
        }
        case LN_KIND_STEPPER: {
            self.primaryLabel.text = LNNSString(n->props.stepper.label);
            NSString *detail = LNNSString(n->props.stepper.detail);
            self.secondaryLabel.text = detail.length > 0
                ? detail
                : [NSString stringWithFormat:@"%llu", (unsigned long long)n->props.stepper.value];
            self.stepper.minimumValue = (double)n->props.stepper.lo;
            self.stepper.maximumValue = (double)n->props.stepper.hi;
            self.stepper.value = (double)n->props.stepper.value;
            self.stepper.accessibilityIdentifier = ident;
            break;
        }
        default:
            break;
    }

    self.suppressControlEvents = NO;
}

- (void)syncSlots {
    LNNode *n = self.wire;
    switch (n->kind) {
        case LN_KIND_BUTTON:
            self.button.enabled = n->slots[0];
            break;
        case LN_KIND_TOGGLE:
            self.toggleSwitch.enabled = n->slots[0];
            break;
        case LN_KIND_PICKER:
        case LN_KIND_TABS:
            self.segmented.enabled = n->slots[0];
            break;
        case LN_KIND_STEPPER:
            self.stepper.enabled = n->slots[0];
            break;
        case LN_KIND_DISCLOSURE:
            self.button.enabled = n->slots[0];
            break;
        case LN_KIND_SCREEN: {
            UIViewController *vc = self.host.rootViewController.topViewController;
            if (vc) {
                if (n->slots[0]) {
                    vc.navigationItem.leftBarButtonItem =
                        [[UIBarButtonItem alloc] initWithTitle:@"Back"
                                                         style:UIBarButtonItemStylePlain
                                                        target:self
                                                        action:@selector(onScreenBack)];
                } else {
                    vc.navigationItem.leftBarButtonItem = nil;
                }
            }
            if ([self.view isKindOfClass:[UIScrollView class]]) {
                UIScrollView *sv = (UIScrollView *)self.view;
                if (n->slots[1] && !self.refreshControl) {
                    UIRefreshControl *rc = [[UIRefreshControl alloc] init];
                    [rc addTarget:self action:@selector(onScreenRefresh) forControlEvents:UIControlEventValueChanged];
                    sv.refreshControl = rc;
                    self.refreshControl = rc;
                } else if (!n->slots[1] && self.refreshControl) {
                    sv.refreshControl = nil;
                    self.refreshControl = nil;
                }
            }
            break;
        }
        default:
            break;
    }
}

/* Control callbacks */

- (void)onButtonTap {
    if (self.suppressControlEvents) return;
    if (self.wire->kind == LN_KIND_LINK) {
        [self.host openExternalURLString:LNNSString(self.wire->props.link.url) completion:nil];
        return;
    }
    if (self.wire->kind == LN_KIND_SHARE) {
        [self.host presentShareText:LNNSString(self.wire->props.share.text)
                             isFile:self.wire->props.share.file
                           fromView:self.button];
        return;
    }
    if (!self.wire->slots[0]) return;
    [self.host emitNode:self slot:0 body:NULL length:0];
}

- (void)onTextFieldChanged:(UITextField *)tf {
    if (self.suppressControlEvents) return;
    [self.host emitNode:self slot:0 stringValue:(tf.text ?: @"")];
}

- (void)onToggleChanged:(UISwitch *)sw {
    if (self.suppressControlEvents) return;
    [self.host emitNode:self slot:0 boolValue:sw.isOn];
}

- (void)onSegmentedChanged:(UISegmentedControl *)seg {
    if (self.suppressControlEvents || seg.selectedSegmentIndex < 0) return;
    [self.host emitNode:self slot:0 natValue:(uint64_t)seg.selectedSegmentIndex];
}

- (void)onStepperChanged:(UIStepper *)st {
    if (self.suppressControlEvents) return;
    uint64_t val = st.value < 0 ? 0 : (uint64_t)st.value;
    [self.host emitNode:self slot:0 natValue:val];
}

- (void)onDisclosureTap {
    if (self.suppressControlEvents) return;
    [self.host emitNode:self slot:0 boolValue:!self.wire->props.disclosure.expanded];
}

- (void)onScreenBack {
    if (self.suppressControlEvents || !self.wire->slots[0]) return;
    [self.host emitNode:self slot:0 body:NULL length:0];
}

- (void)onScreenRefresh {
    [self.refreshControl endRefreshing];
    if (self.suppressControlEvents || !self.wire->slots[1]) return;
    [self.host emitNode:self slot:1 body:NULL length:0];
}

@end

@implementation LNAppleHost {
    LNHostBackend _backend;
    uint64_t _handle;
    LNNode *_wireRoot;
    LNHostNode *_hostRoot;
    UIViewController *_contentVC;
    UINavigationController *_navController;
    uint64_t _currentFrame;
    uint64_t _rejectCount;
}

- (instancetype)initWithBackend:(LNHostBackend)backend {
    self = [super init];
    if (self) {
        _backend = backend;
        _contentVC = [[UIViewController alloc] init];
        _contentVC.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
        _navController = [[UINavigationController alloc] initWithRootViewController:_contentVC];
        NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
        [nc addObserver:self
               selector:@selector(onKeyboardFrameChange:)
                   name:UIKeyboardWillChangeFrameNotification
                 object:nil];
        [nc addObserver:self
               selector:@selector(onKeyboardWillHide:)
                   name:UIKeyboardWillHideNotification
                 object:nil];
    }
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self stop];
}

- (void)applyKeyboardBottomInset:(CGFloat)inset {
    if (![_hostRoot.view isKindOfClass:[UIScrollView class]]) return;
    UIScrollView *sv = (UIScrollView *)_hostRoot.view;
    UIEdgeInsets ci = sv.contentInset;
    ci.bottom = inset;
    sv.contentInset = ci;
    UIEdgeInsets si = sv.verticalScrollIndicatorInsets;
    si.bottom = inset;
    sv.verticalScrollIndicatorInsets = si;
}

- (void)onKeyboardFrameChange:(NSNotification *)note {
    CGRect endFrame = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    if (![_hostRoot.view isKindOfClass:[UIScrollView class]]) return;
    UIScrollView *sv = (UIScrollView *)_hostRoot.view;
    CGRect local = [sv convertRect:endFrame fromView:nil];
    CGFloat overlap = CGRectGetMaxY(sv.bounds) - CGRectGetMinY(local);
    if (overlap < 0) overlap = 0;
    [self applyKeyboardBottomInset:overlap];
}

- (void)onKeyboardWillHide:(NSNotification *)note {
    (void)note;
    [self applyKeyboardBottomInset:0];
}

- (UINavigationController *)rootViewController { return _navController; }
- (uint64_t)currentFrame { return _currentFrame; }
- (uint64_t)rejectCount { return _rejectCount; }

- (void)startWithWidth:(uint32_t)width dark:(BOOL)dark {
    if (_handle != 0) [self stop];
    _handle = _backend.init_fn(width, dark ? 1 : 0);
    if (_handle == 0) return;
    size_t len = 0;
    uint8_t *bytes = _backend.take_patches_fn(_handle, &len);
    if (bytes) {
        [self handleStepResultBytes:bytes length:len];
        free(bytes);
    }
    [self drainPendingAsks];
}

- (void)updateEnvWidth:(uint32_t)width dark:(BOOL)dark {
    if (_handle == 0 || !_backend.set_env_fn) return;
    size_t len = 0;
    uint8_t *bytes = _backend.set_env_fn(_handle, width, dark ? 1 : 0, &len);
    if (bytes) {
        [self handleStepResultBytes:bytes length:len];
        free(bytes);
    }
    [self drainPendingAsks];
}

- (void)stop {
    if (_handle != 0 && _backend.free_fn) {
        _backend.free_fn(_handle);
        _handle = 0;
    }
    if (_wireRoot) {
        ln_node_free(_wireRoot);
        _wireRoot = NULL;
    }
    _hostRoot = nil;
}

/* Tree construction & incremental patch application */

- (LNHostNode *)buildHostSubtreeForWire:(LNNode *)wire parent:(LNHostNode * _Nullable)parent {
    LNHostNode *hn = [[LNHostNode alloc] initWithHost:self wire:wire];
    hn.parent = parent;
    for (size_t i = 0; i < wire->kid_count; i++) {
        LNHostNode *child = [self buildHostSubtreeForWire:wire->kids[i] parent:hn];
        [hn.children addObject:child];
        if (hn.childrenStack) {
            [hn.childrenStack addArrangedSubview:child.view];
        }
    }
    return hn;
}

- (void)mountRootHostNode:(LNHostNode *)hn {
    for (UIView *sub in [_contentVC.view.subviews copy]) {
        [sub removeFromSuperview];
    }
    _hostRoot = hn;
    UIView *v = hn.view;
    v.translatesAutoresizingMaskIntoConstraints = NO;
    [_contentVC.view addSubview:v];
    [NSLayoutConstraint activateConstraints:@[
        [v.topAnchor constraintEqualToAnchor:_contentVC.view.topAnchor],
        [v.bottomAnchor constraintEqualToAnchor:_contentVC.view.bottomAnchor],
        [v.leadingAnchor constraintEqualToAnchor:_contentVC.view.leadingAnchor],
        [v.trailingAnchor constraintEqualToAnchor:_contentVC.view.trailingAnchor],
    ]];
    [hn syncPropsAndDecor];
    [hn syncSlots];
}

- (LNHostNode * _Nullable)hostNodeAtPath:(const uint64_t *)path length:(size_t)len {
    LNHostNode *cur = _hostRoot;
    for (size_t i = 0; i < len; i++) {
        if (!cur || path[i] >= cur.children.count) return nil;
        cur = cur.children[(NSUInteger)path[i]];
    }
    return cur;
}

- (LNNode * _Nullable)wireNodeAtPath:(const uint64_t *)path length:(size_t)len {
    LNNode *cur = _wireRoot;
    for (size_t i = 0; i < len; i++) {
        if (!cur || path[i] >= cur->kid_count) return NULL;
        cur = cur->kids[(size_t)path[i]];
    }
    return cur;
}

- (void)applySinglePatch:(const LNPatch *)p {
    if (!ln_apply_patch(p, &_wireRoot)) {
        return;
    }
    switch (p->tag) {
        case LN_PATCH_REPLACE_ROOT: {
            LNHostNode *root = [self buildHostSubtreeForWire:_wireRoot parent:nil];
            [self mountRootHostNode:root];
            break;
        }
        case LN_PATCH_UPDATE_DECOR:
        case LN_PATCH_UPDATE_PROPS: {
            LNHostNode *hn = [self hostNodeAtPath:p->path length:p->path_len];
            LNNode *wn = [self wireNodeAtPath:p->path length:p->path_len];
            if (hn && wn) {
                hn.wire = wn;
                [hn syncPropsAndDecor];
            }
            break;
        }
        case LN_PATCH_UPDATE_SLOTS: {
            LNHostNode *hn = [self hostNodeAtPath:p->path length:p->path_len];
            LNNode *wn = [self wireNodeAtPath:p->path length:p->path_len];
            if (hn && wn) {
                hn.wire = wn;
                [hn syncSlots];
            }
            break;
        }
        case LN_PATCH_INSERT_CHILD: {
            LNHostNode *parent = [self hostNodeAtPath:p->path length:p->path_len];
            LNNode *wparent = [self wireNodeAtPath:p->path length:p->path_len];
            size_t idx = (size_t)p->u.insert_child.index;
            if (parent && wparent && idx < wparent->kid_count) {
                LNHostNode *child = [self buildHostSubtreeForWire:wparent->kids[idx] parent:parent];
                [parent.children insertObject:child atIndex:(NSUInteger)idx];
                if (parent.childrenStack) {
                    [parent.childrenStack insertArrangedSubview:child.view atIndex:(NSUInteger)idx];
                }
            }
            break;
        }
        case LN_PATCH_REMOVE_CHILD: {
            LNHostNode *parent = [self hostNodeAtPath:p->path length:p->path_len];
            NSUInteger idx = (NSUInteger)p->u.remove_child.index;
            if (parent && idx < parent.children.count) {
                LNHostNode *child = parent.children[idx];
                [parent.children removeObjectAtIndex:idx];
                if (parent.childrenStack) {
                    [parent.childrenStack removeArrangedSubview:child.view];
                }
                [child.view removeFromSuperview];
            }
            break;
        }
        case LN_PATCH_MOVE_CHILD: {
            LNHostNode *parent = [self hostNodeAtPath:p->path length:p->path_len];
            NSUInteger from = (NSUInteger)p->u.move_child.from_idx;
            NSUInteger to = (NSUInteger)p->u.move_child.to_idx;
            if (parent && from < parent.children.count && to < parent.children.count && from != to) {
                LNHostNode *child = parent.children[from];
                [parent.children removeObjectAtIndex:from];
                [parent.children insertObject:child atIndex:to];
                if (parent.childrenStack) {
                    [parent.childrenStack removeArrangedSubview:child.view];
                    [parent.childrenStack insertArrangedSubview:child.view atIndex:to];
                }
            }
            break;
        }
    }
}

- (void)handleStepResultBytes:(const uint8_t *)bytes length:(size_t)len {
    LNStepResult res;
    if (!ln_step_result_decode(bytes, len, &res)) {
        return;
    }
    if (res.status == LN_STEP_REJECT) {
        _rejectCount += 1;
        _currentFrame = res.frame;
        for (size_t i = 0; i < res.patches.count; i++) {
            [self applySinglePatch:&res.patches.items[i]];
        }
    } else if (res.status == LN_STEP_PRESENT) {
        _currentFrame = res.frame;
        for (size_t i = 0; i < res.patches.count; i++) {
            [self applySinglePatch:&res.patches.items[i]];
        }
    }
    ln_step_result_free(&res);
}

/* Event emission */

- (BOOL)computePlacesForNode:(LNHostNode *)target outPlaces:(uint64_t **)outPlaces outLen:(size_t *)outLen {
    NSMutableArray<NSNumber *> *rev = [NSMutableArray array];
    LNHostNode *cur = target;
    while (cur && cur.parent) {
        NSUInteger idx = [cur.parent.children indexOfObjectIdenticalTo:cur];
        if (idx == NSNotFound) return NO;
        [rev addObject:@(idx)];
        cur = cur.parent;
    }
    if (cur != _hostRoot) return NO;
    size_t n = (size_t)rev.count;
    uint64_t *places = n ? (uint64_t *)calloc(n, sizeof(uint64_t)) : NULL;
    for (size_t i = 0; i < n; i++) {
        places[i] = (uint64_t)[rev[n - 1 - i] unsignedLongLongValue];
    }
    *outPlaces = places;
    *outLen = n;
    return YES;
}

- (void)emitNode:(LNHostNode *)hnode slot:(uint64_t)slot body:(const uint8_t *)body length:(size_t)len {
    if (_handle == 0 || !_wireRoot) return;
    uint64_t *places = NULL;
    size_t placesLen = 0;
    if (![self computePlacesForNode:hnode outPlaces:&places outLen:&placesLen]) return;

    LNEvent ev;
    BOOL ok = ln_wire_touch_event(_wireRoot, _currentFrame, places, placesLen, slot, body, len, &ev);
    free(places);
    if (!ok) return;

    LNBuf enc;
    ln_buf_init(&enc);
    BOOL encoded = ln_event_encode(&ev, &enc);
    ln_event_free(&ev);
    if (!encoded) {
        ln_buf_free(&enc);
        return;
    }

    size_t outLen = 0;
    uint8_t *resp = _backend.step_event_fn(_handle, enc.data, enc.len, &outLen);
    ln_buf_free(&enc);
    if (resp) {
        [self handleStepResultBytes:resp length:outLen];
        free(resp);
    }
    [self drainPendingAsks];
}

- (void)emitNode:(LNHostNode *)hnode slot:(uint64_t)slot stringValue:(NSString *)str {
    NSData *utf8 = [str dataUsingEncoding:NSUTF8StringEncoding];
    LNBuf b;
    ln_buf_init(&b);
    if (ln_put_str(&b, (const char *)utf8.bytes, (size_t)utf8.length)) {
        [self emitNode:hnode slot:slot body:b.data length:b.len];
    }
    ln_buf_free(&b);
}

- (void)emitNode:(LNHostNode *)hnode slot:(uint64_t)slot boolValue:(BOOL)val {
    uint8_t b = val ? 1u : 0u;
    [self emitNode:hnode slot:slot body:&b length:1];
}

- (void)emitNode:(LNHostNode *)hnode slot:(uint64_t)slot natValue:(uint64_t)val {
    LNBuf b;
    ln_buf_init(&b);
    if (ln_put_nat(&b, val)) {
        [self emitNode:hnode slot:slot body:b.data length:b.len];
    }
    ln_buf_free(&b);
}

/* Capability dispatch (`Out.ask`) */

- (void)replyCallId:(uint64_t)callId isOk:(BOOL)isOk errCode:(uint32_t)errCode payload:(const uint8_t *)data length:(size_t)len {
    if (_handle == 0 || !_backend.reply_cap_fn) return;
    size_t outLen = 0;
    uint8_t *resp = _backend.reply_cap_fn(_handle, callId, isOk ? 1 : 0, errCode, data, len, &outLen);
    if (resp) {
        [self handleStepResultBytes:resp length:outLen];
        free(resp);
    }
    [self drainPendingAsks];
}

- (void)openExternalURLString:(NSString *)urlStr completion:(void (^ _Nullable)(BOOL opened))completion {
    NSURL *url = [NSURL URLWithString:urlStr];
    if (!url) {
        if (completion) completion(NO);
        return;
    }
    id<LNAppleHostDelegate> del = self.delegate;
    if (del && [del respondsToSelector:@selector(lnHost:openURL:completion:)]) {
        [del lnHost:self openURL:url completion:^(BOOL opened) {
            if (completion) completion(opened);
        }];
        return;
    }
    [[UIApplication sharedApplication] openURL:url options:@{} completionHandler:^(BOOL success) {
        if (completion) completion(success);
    }];
}

- (void)presentShareText:(NSString *)text isFile:(BOOL)isFile fromView:(UIView *)source {
    id item = isFile ? [NSURL fileURLWithPath:text] : text;
    if (!item) return;
    UIActivityViewController *avc = [[UIActivityViewController alloc] initWithActivityItems:@[item]
                                                                      applicationActivities:nil];
    avc.popoverPresentationController.sourceView = source;
    avc.popoverPresentationController.sourceRect = source.bounds;
    [_navController presentViewController:avc animated:YES completion:nil];
}

- (void)drainPendingAsks {
    if (_handle == 0 || !_backend.drain_asks_fn) return;
    size_t len = 0;
    uint8_t *bytes = _backend.drain_asks_fn(_handle, &len);
    if (!bytes) return;

    LNAskList asks;
    BOOL ok = ln_ask_list_decode(bytes, len, &asks);
    free(bytes);
    if (!ok) return;

    for (size_t i = 0; i < asks.count; i++) {
        const LNAsk *a = &asks.items[i];
        if (a->tag == LN_ASK_CALL && a->cap == kLNCapOpenUrl) {
            size_t pos = 0;
            LNStr urlStr = { NULL, 0 };
            if (ln_get_str(a->bytes, a->bytes_len, &pos, &urlStr) && pos == a->bytes_len) {
                NSString *nsUrl = LNNSString(urlStr);
                free(urlStr.data);
                uint64_t callId = a->id;
                __weak typeof(self) weakSelf = self;
                [self openExternalURLString:nsUrl completion:^(BOOL opened) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        __strong typeof(weakSelf) strongSelf = weakSelf;
                        if (!strongSelf) return;
                        uint8_t respByte = opened ? 1u : 0u;
                        [strongSelf replyCallId:callId isOk:YES errCode:0 payload:&respByte length:1];
                    });
                }];
            } else {
                free(urlStr.data);
                [self replyCallId:a->id isOk:NO errCode:0xE001 payload:NULL length:0];
            }
        } else if (a->tag == LN_ASK_CALL) {
            [self replyCallId:a->id isOk:NO errCode:0xE002 payload:NULL length:0];
        }
    }
    ln_ask_list_free(&asks);
}

/* Text field / text view delegate helpers */

- (LNHostNode * _Nullable)findNodeForTextField:(UITextField *)tf inNode:(LNHostNode * _Nullable)cur {
    if (!cur) return nil;
    if (cur.textField == tf) return cur;
    for (LNHostNode *c in cur.children) {
        LNHostNode *found = [self findNodeForTextField:tf inNode:c];
        if (found) return found;
    }
    return nil;
}

- (LNHostNode * _Nullable)findNodeForTextView:(UITextView *)tv inNode:(LNHostNode * _Nullable)cur {
    if (!cur) return nil;
    if (cur.textView == tv) return cur;
    for (LNHostNode *c in cur.children) {
        LNHostNode *found = [self findNodeForTextView:tv inNode:c];
        if (found) return found;
    }
    return nil;
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    LNHostNode *hn = [self findNodeForTextField:textField inNode:_hostRoot];
    if (hn && hn.wire && hn.wire->slot_count > 1 && hn.wire->slots[1]) {
        [self emitNode:hn slot:1 body:NULL length:0];
    }
    [textField resignFirstResponder];
    return YES;
}

- (void)textViewDidChange:(UITextView *)textView {
    LNHostNode *hn = [self findNodeForTextView:textView inNode:_hostRoot];
    if (hn && !hn.suppressControlEvents) {
        [self emitNode:hn slot:0 stringValue:(textView.text ?: @"")];
    }
}

@end
