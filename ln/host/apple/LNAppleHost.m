#import "LNAppleHost.h"
#import <CoreImage/CoreImage.h>

/* Built-in capability IDs matching ln/LN/Core/Cap.lean */
static const uint64_t kLNCapOpenUrl      = 0x0101ULL;
static const uint64_t kLNCapClipboardGet = 0x0601ULL;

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
- (void)handleSheetDidDismiss:(LNHostNode *)sheetNode;
@end

/**
 * Mirrors one node of the live `Wire UI` tree alongside its native UIKit views.
 */
@interface LNHostNode : NSObject <UITabBarDelegate, UIAdaptivePresentationControllerDelegate>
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
@property (nonatomic, strong, nullable) UITabBar *tabBar;
@property (nonatomic, strong, nullable) UIStepper *stepper;
@property (nonatomic, strong, nullable) UIImageView *imageView;
@property (nonatomic, strong, nullable) UIRefreshControl *refreshControl;
@property (nonatomic, strong, nullable) UIViewController *modalContentVC;
@property (nonatomic, strong, nullable) UINavigationController *modalNavVC;
@property (nonatomic, copy, nullable) NSArray<NSString *> *cachedSegmentTitles;
@property (nonatomic, copy, nullable) NSArray<NSString *> *cachedTabKey;
@property (nonatomic, assign) BOOL suppressControlEvents;
@property (nonatomic, assign) BOOL hadAutofocus;

- (void)syncPropsAndDecor;
- (void)syncSlots;
- (void)syncSplitVisibility;
- (void)onScreenBack;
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
        case LN_KIND_ROW: {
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
        case LN_KIND_TOOLBAR: {
            UIStackView *sv = [[UIStackView alloc] init];
            sv.axis = UILayoutConstraintAxisHorizontal;
            sv.spacing = 12.0;
            sv.alignment = UIStackViewAlignmentCenter;
            sv.distribution = UIStackViewDistributionEqualSpacing;
            sv.layoutMargins = UIEdgeInsetsMake(4.0, 0.0, 4.0, 0.0);
            sv.layoutMarginsRelativeArrangement = YES;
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
        case LN_KIND_SCREEN: {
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
        case LN_KIND_SHEET: {
            /* Zero-height hidden placeholder in parent layout; real content lives in modalNavVC */
            UIView *placeholder = [[UIView alloc] init];
            placeholder.hidden = YES;
            placeholder.translatesAutoresizingMaskIntoConstraints = NO;
            self.view = placeholder;

            UIViewController *vc = [[UIViewController alloc] init];
            vc.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

            UIScrollView *scroll = [[UIScrollView alloc] init];
            scroll.backgroundColor = [UIColor systemGroupedBackgroundColor];
            scroll.alwaysBounceVertical = YES;
            scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
            scroll.translatesAutoresizingMaskIntoConstraints = NO;
            [vc.view addSubview:scroll];

            UIStackView *content = [[UIStackView alloc] init];
            content.axis = UILayoutConstraintAxisVertical;
            content.spacing = 16.0;
            content.alignment = UIStackViewAlignmentFill;
            content.translatesAutoresizingMaskIntoConstraints = NO;
            [scroll addSubview:content];

            [NSLayoutConstraint activateConstraints:@[
                [scroll.topAnchor constraintEqualToAnchor:vc.view.topAnchor],
                [scroll.bottomAnchor constraintEqualToAnchor:vc.view.bottomAnchor],
                [scroll.leadingAnchor constraintEqualToAnchor:vc.view.leadingAnchor],
                [scroll.trailingAnchor constraintEqualToAnchor:vc.view.trailingAnchor],
                [content.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:16.0],
                [content.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24.0],
                [content.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:16.0],
                [content.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-16.0],
                [content.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-32.0],
            ]];

            UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
            nav.modalPresentationStyle = UIModalPresentationPageSheet;
            nav.presentationController.delegate = self;

            self.modalContentVC = vc;
            self.modalNavVC = nav;
            self.childrenStack = content;
            break;
        }
        case LN_KIND_TABS: {
            UIView *container = [[UIView alloc] init];
            container.backgroundColor = [UIColor systemGroupedBackgroundColor];
            container.translatesAutoresizingMaskIntoConstraints = NO;

            UIStackView *body = [[UIStackView alloc] init];
            body.axis = UILayoutConstraintAxisVertical;
            body.alignment = UIStackViewAlignmentFill;
            body.distribution = UIStackViewDistributionFill;
            body.translatesAutoresizingMaskIntoConstraints = NO;

            UITabBar *bar = [[UITabBar alloc] init];
            bar.delegate = self;
            bar.translatesAutoresizingMaskIntoConstraints = NO;

            [container addSubview:body];
            [container addSubview:bar];
            [NSLayoutConstraint activateConstraints:@[
                [body.topAnchor constraintEqualToAnchor:container.topAnchor],
                [body.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
                [body.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
                [body.bottomAnchor constraintEqualToAnchor:bar.topAnchor],
                [bar.leadingAnchor constraintEqualToAnchor:container.leadingAnchor],
                [bar.trailingAnchor constraintEqualToAnchor:container.trailingAnchor],
                [bar.bottomAnchor constraintEqualToAnchor:container.safeAreaLayoutGuide.bottomAnchor],
            ]];

            self.tabBar = bar;
            self.childrenStack = body;
            self.view = container;
            break;
        }
        case LN_KIND_SPLIT: {
            UIStackView *sv = [[UIStackView alloc] init];
            sv.axis = UILayoutConstraintAxisHorizontal;
            sv.spacing = 1.0;
            sv.alignment = UIStackViewAlignmentFill;
            sv.distribution = UIStackViewDistributionFillEqually;
            sv.backgroundColor = [UIColor systemGroupedBackgroundColor];
            sv.translatesAutoresizingMaskIntoConstraints = NO;
            self.childrenStack = sv;
            self.view = sv;
            break;
        }
        case LN_KIND_ALERT: {
            /* Zero-height hidden placeholder; presented natively via UIAlertController */
            UIView *placeholder = [[UIView alloc] init];
            placeholder.hidden = YES;
            placeholder.translatesAutoresizingMaskIntoConstraints = NO;
            self.view = placeholder;
            self.childrenStack = nil;
            break;
        }
        case LN_KIND_PICKER: {
            UIStackView *row = [[UIStackView alloc] init];
            row.axis = UILayoutConstraintAxisHorizontal;
            row.spacing = 12.0;
            row.alignment = UIStackViewAlignmentCenter;
            UILabel *lbl = [[UILabel alloc] init];
            lbl.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            [lbl setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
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
        case LN_KIND_PAGE: {
            UILabel *lbl = [[UILabel alloc] init];
            lbl.numberOfLines = 0;
            lbl.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            self.primaryLabel = lbl;
            self.view = lbl;
            break;
        }
        case LN_KIND_DOCUMENT: {
            UIStackView *card = [[UIStackView alloc] init];
            card.axis = UILayoutConstraintAxisVertical;
            card.spacing = 10.0;
            card.alignment = UIStackViewAlignmentLeading;
            card.layoutMargins = UIEdgeInsetsMake(14.0, 14.0, 14.0, 14.0);
            card.layoutMarginsRelativeArrangement = YES;
            card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
            card.layer.cornerRadius = 10.0;
            card.translatesAutoresizingMaskIntoConstraints = NO;

            UILabel *lbl = [[UILabel alloc] init];
            lbl.numberOfLines = 0;
            lbl.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
            [card addArrangedSubview:lbl];

            UIButton *linkBtn = [UIButton buttonWithType:UIButtonTypeSystem];
            [linkBtn setTitle:@"Open the offer" forState:UIControlStateNormal];
            linkBtn.accessibilityIdentifier = @"document-link";
            [linkBtn addTarget:self action:@selector(onDocumentLinkTap) forControlEvents:UIControlEventTouchUpInside];
            [card addArrangedSubview:linkBtn];

            self.primaryLabel = lbl;
            self.button = linkBtn;
            self.view = card;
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
            [val setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
            UIStepper *st = [[UIStepper alloc] init];
            st.stepValue = 1.0;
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

- (void)syncSplitVisibility {
    LNNode *n = self.wire;
    if (!n || n->kind != LN_KIND_SPLIT) return;
    NSUInteger count = self.children.count;
    if (count == 0) return;
    BOOL narrow = (self.host.viewportWidth < 700);
    NSUInteger activeIdx = (NSUInteger)n->props.split.shown;
    if (activeIdx >= count) activeIdx = count - 1;
    for (NSUInteger i = 0; i < count; i++) {
        self.children[i].view.hidden = narrow ? (i != activeIdx) : NO;
    }
}

- (void)maybeApplyAutofocus {
    LNNode *n = self.wire;
    BOOL want = n && n->decor.autofocus;
    if (want && !self.hadAutofocus) {
        self.hadAutofocus = YES;
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) s = weakSelf;
            if (!s) return;
            if (s.textField && s.textField.window) {
                [s.textField becomeFirstResponder];
            } else if (s.textView && s.textView.window) {
                [s.textView becomeFirstResponder];
            }
        });
    } else if (!want) {
        self.hadAutofocus = NO;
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
            if (n->decor.selected && n->props.button.role == LN_BTN_PLAIN) {
                cfg = [UIButtonConfiguration tintedButtonConfiguration];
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
            [self maybeApplyAutofocus];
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
            [self maybeApplyAutofocus];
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
            self.view.accessibilityIdentifier = ident;
            break;
        }
        case LN_KIND_SHEET: {
            self.modalContentVC.navigationItem.title = LNNSString(n->props.sheet.title);
            self.modalNavVC.navigationBar.prefersLargeTitles = n->props.sheet.large_title;
            self.modalContentVC.view.accessibilityIdentifier = ident;
            if (@available(iOS 15.0, *)) {
                UISheetPresentationController *sheet = self.modalNavVC.sheetPresentationController;
                if (sheet) {
                    sheet.detents = (n->props.sheet.size == LN_SHEET_MEDIUM)
                        ? @[ [UISheetPresentationControllerDetent mediumDetent],
                             [UISheetPresentationControllerDetent largeDetent] ]
                        : @[ [UISheetPresentationControllerDetent largeDetent] ];
                    sheet.prefersGrabberVisible = YES;
                }
            }
            break;
        }
        case LN_KIND_TABS: {
            NSMutableArray<NSString *> *key = [NSMutableArray arrayWithCapacity:n->props.tabs.labels.count * 2];
            for (size_t i = 0; i < n->props.tabs.labels.count; i++) {
                [key addObject:LNNSString(n->props.tabs.labels.items[i])];
                NSString *icon = (i < n->props.tabs.icons.count) ? LNNSString(n->props.tabs.icons.items[i]) : @"";
                [key addObject:icon];
            }
            if (![self.cachedTabKey isEqualToArray:key]) {
                self.cachedTabKey = [key copy];
                NSMutableArray<UITabBarItem *> *items = [NSMutableArray arrayWithCapacity:n->props.tabs.labels.count];
                for (size_t i = 0; i < n->props.tabs.labels.count; i++) {
                    NSString *title = LNNSString(n->props.tabs.labels.items[i]);
                    NSString *iconName = (i < n->props.tabs.icons.count) ? LNNSString(n->props.tabs.icons.items[i]) : @"";
                    UIImage *img = iconName.length > 0 ? [UIImage systemImageNamed:iconName] : nil;
                    UITabBarItem *item = [[UITabBarItem alloc] initWithTitle:title image:img tag:(NSInteger)i];
                    item.accessibilityIdentifier = [NSString stringWithFormat:@"tab-%zu", i];
                    [items addObject:item];
                }
                [self.tabBar setItems:items animated:NO];
            }
            if (n->props.tabs.selected < self.tabBar.items.count) {
                self.tabBar.selectedItem = self.tabBar.items[(NSUInteger)n->props.tabs.selected];
            }
            self.tabBar.accessibilityIdentifier = ident;
            break;
        }
        case LN_KIND_SPLIT: {
            self.view.accessibilityIdentifier = ident;
            [self syncSplitVisibility];
            break;
        }
        case LN_KIND_ALERT: {
            self.view.accessibilityIdentifier = ident;
            break;
        }
        case LN_KIND_PICKER: {
            self.primaryLabel.text = LNNSString(n->props.picker.label);
            NSMutableArray<NSString *> *titles = [NSMutableArray arrayWithCapacity:n->props.picker.options.count];
            for (size_t i = 0; i < n->props.picker.options.count; i++) {
                [titles addObject:LNNSString(n->props.picker.options.items[i])];
            }
            if (![self.cachedSegmentTitles isEqualToArray:titles]) {
                self.cachedSegmentTitles = [titles copy];
                [self.segmented removeAllSegments];
                for (NSUInteger i = 0; i < titles.count; i++) {
                    [self.segmented insertSegmentWithTitle:titles[i] atIndex:i animated:NO];
                }
            }
            if (n->props.picker.selected < titles.count) {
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
            self.button.hidden = !n->slots[0];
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
            NSString *title = LNNSString(n->props.disclosure.title);
            NSString *prefix = n->props.disclosure.expanded ? @"▾ " : @"▸ ";
            [self.button setTitle:[prefix stringByAppendingString:title]
                         forState:UIControlStateNormal];
            self.childrenStack.hidden = !n->props.disclosure.expanded;
            self.button.accessibilityIdentifier = ident;
            self.button.accessibilityLabel = title;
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
            self.segmented.enabled = n->slots[0];
            break;
        case LN_KIND_TABS:
            self.tabBar.userInteractionEnabled = n->slots[0];
            break;
        case LN_KIND_STEPPER:
            self.stepper.enabled = n->slots[0];
            break;
        case LN_KIND_DISCLOSURE:
            self.button.enabled = n->slots[0];
            break;
        case LN_KIND_DOCUMENT:
            self.button.hidden = !n->slots[0];
            break;
        case LN_KIND_SCREEN: {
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

/* UITabBarDelegate */

- (void)tabBar:(UITabBar *)tabBar didSelectItem:(UITabBarItem *)item {
    (void)tabBar;
    if (self.suppressControlEvents || !self.wire->slots[0]) return;
    [self.host emitNode:self slot:0 natValue:(uint64_t)item.tag];
}

/* UIAdaptivePresentationControllerDelegate */

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    (void)presentationController;
    [self.host handleSheetDidDismiss:self];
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

- (void)onDocumentLinkTap {
    if (self.suppressControlEvents || !self.wire->slots[0]) return;
    [self.host emitNode:self slot:0 stringValue:@"http://127.0.0.1/link?who=me"];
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
    uint32_t _viewportWidth;
    LNHostNode *_presentedModalNode;
    UIViewController *_presentedModalVC;
    __weak LNHostNode *_activeBackScreen;
    NSMutableDictionary<NSNumber *, dispatch_source_t> *_timers;
    NSMutableSet<NSNumber *> *_activeSubs;
}

- (instancetype)initWithBackend:(LNHostBackend)backend {
    self = [super init];
    if (self) {
        _backend = backend;
        _viewportWidth = 390;
        _timers = [NSMutableDictionary dictionary];
        _activeSubs = [NSMutableSet set];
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

- (UIScrollView * _Nullable)activeScrollViewInNode:(LNHostNode * _Nullable)cur {
    if (!cur || cur.view.hidden) return nil;
    if ([cur.view isKindOfClass:[UIScrollView class]]) return (UIScrollView *)cur.view;
    for (LNHostNode *c in cur.children) {
        UIScrollView *found = [self activeScrollViewInNode:c];
        if (found) return found;
    }
    return nil;
}

- (void)applyKeyboardBottomInset:(CGFloat)inset {
    UIScrollView *sv = [self activeScrollViewInNode:_hostRoot];
    if (!sv) return;
    UIEdgeInsets ci = sv.contentInset;
    ci.bottom = inset;
    sv.contentInset = ci;
    UIEdgeInsets si = sv.verticalScrollIndicatorInsets;
    si.bottom = inset;
    sv.verticalScrollIndicatorInsets = si;
}

- (void)onKeyboardFrameChange:(NSNotification *)note {
    CGRect endFrame = [note.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue];
    UIScrollView *sv = [self activeScrollViewInNode:_hostRoot];
    if (!sv) return;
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
- (uint32_t)viewportWidth { return _viewportWidth; }

- (void)startWithWidth:(uint32_t)width dark:(BOOL)dark {
    if (_handle != 0) [self stop];
    _viewportWidth = width > 0 ? width : 390;
    _handle = _backend.init_fn(_viewportWidth, dark ? 1 : 0);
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
    _viewportWidth = width > 0 ? width : 390;
    if (_hostRoot) {
        [self refreshSplitVisibilityInNode:_hostRoot];
    }
    if (_handle == 0 || !_backend.set_env_fn) return;
    size_t len = 0;
    uint8_t *bytes = _backend.set_env_fn(_handle, _viewportWidth, dark ? 1 : 0, &len);
    if (bytes) {
        [self handleStepResultBytes:bytes length:len];
        free(bytes);
    }
    [self drainPendingAsks];
}

- (void)refreshSplitVisibilityInNode:(LNHostNode *)node {
    if (node.wire && node.wire->kind == LN_KIND_SPLIT) {
        [node syncSplitVisibility];
    }
    for (LNHostNode *c in node.children) {
        [self refreshSplitVisibilityInNode:c];
    }
}

- (void)cancelAllTimersAndSubs {
    for (dispatch_source_t t in _timers.allValues) {
        dispatch_source_cancel(t);
    }
    [_timers removeAllObjects];
    id<LNAppleHostDelegate> del = self.delegate;
    if (del && [del respondsToSelector:@selector(lnHost:stopId:)]) {
        for (NSNumber *sid in [_activeSubs copy]) {
            [del lnHost:self stopId:sid.unsignedLongLongValue];
        }
    }
    [_activeSubs removeAllObjects];
}

- (void)stop {
    [self cancelAllTimersAndSubs];
    if (_presentedModalVC && _presentedModalVC.presentingViewController) {
        [_presentedModalVC dismissViewControllerAnimated:NO completion:nil];
    }
    _presentedModalNode = nil;
    _presentedModalVC = nil;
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
    if (wire->kind == LN_KIND_SPLIT) {
        [hn syncSplitVisibility];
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
    BOOL pinToSafeTop = (hn.wire && (hn.wire->kind == LN_KIND_TABS || hn.wire->kind == LN_KIND_SPLIT));
    NSLayoutYAxisAnchor *topAnchor = pinToSafeTop
        ? _contentVC.view.safeAreaLayoutGuide.topAnchor
        : _contentVC.view.topAnchor;
    [NSLayoutConstraint activateConstraints:@[
        [v.topAnchor constraintEqualToAnchor:topAnchor],
        [v.bottomAnchor constraintEqualToAnchor:_contentVC.view.bottomAnchor],
        [v.leadingAnchor constraintEqualToAnchor:_contentVC.view.leadingAnchor],
        [v.trailingAnchor constraintEqualToAnchor:_contentVC.view.trailingAnchor],
    ]];
    [hn syncPropsAndDecor];
    [hn syncSlots];
    [hn syncSplitVisibility];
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
                if (wparent->kind == LN_KIND_SPLIT) {
                    [parent syncSplitVisibility];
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
                if (parent.wire && parent.wire->kind == LN_KIND_SPLIT) {
                    [parent syncSplitVisibility];
                }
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
                if (parent.wire && parent.wire->kind == LN_KIND_SPLIT) {
                    [parent syncSplitVisibility];
                }
            }
            break;
        }
    }
}

/* Post-patch navigation bar & modal (sheet/alert) reconciliation */

- (LNHostNode * _Nullable)findVisibleScreenInNode:(LNHostNode * _Nullable)cur {
    if (!cur || !cur.wire) return nil;
    if (cur.wire->kind == LN_KIND_SHEET || cur.wire->kind == LN_KIND_ALERT) return nil;
    if (cur.view.hidden) return nil;
    if (cur.wire->kind == LN_KIND_SCREEN) return cur;
    for (LNHostNode *c in cur.children) {
        LNHostNode *found = [self findVisibleScreenInNode:c];
        if (found) return found;
    }
    return nil;
}

- (void)collectModalsInNode:(LNHostNode * _Nullable)cur
                  outAlert:(LNHostNode * __autoreleasing *)outAlert
                  outSheet:(LNHostNode * __autoreleasing *)outSheet {
    if (!cur || !cur.wire) return;
    if (cur.wire->kind == LN_KIND_ALERT) {
        if (!*outAlert) *outAlert = cur;
        return;
    }
    if (cur.wire->kind == LN_KIND_SHEET) {
        if (!*outSheet) *outSheet = cur;
        return;
    }
    if (cur.view.hidden) return;
    for (LNHostNode *c in cur.children) {
        [self collectModalsInNode:c outAlert:outAlert outSheet:outSheet];
    }
}

- (UIAlertController *)buildAlertControllerForNode:(LNHostNode *)alertNode {
    LNNode *n = alertNode.wire;
    UIAlertControllerStyle style = (n->props.alert.style == LN_ALERT_ACTION_SHEET)
        ? UIAlertControllerStyleActionSheet
        : UIAlertControllerStyleAlert;
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:LNNSString(n->props.alert.title)
                                                                message:LNNSString(n->props.alert.message)
                                                         preferredStyle:style];
    __weak typeof(self) weakSelf = self;
    for (LNHostNode *btnNode in alertNode.children) {
        if (!btnNode.wire || btnNode.wire->kind != LN_KIND_BUTTON) continue;
        NSString *title = LNNSString(btnNode.wire->props.button.label);
        UIAlertActionStyle aStyle = UIAlertActionStyleDefault;
        if (btnNode.wire->props.button.role == LN_BTN_DESTRUCTIVE) aStyle = UIAlertActionStyleDestructive;
        else if (btnNode.wire->props.button.role == LN_BTN_CANCEL) aStyle = UIAlertActionStyleCancel;
        __weak LNHostNode *weakBtn = btnNode;
        UIAlertAction *act = [UIAlertAction actionWithTitle:title
                                                      style:aStyle
                                                    handler:^(UIAlertAction * _Nonnull action) {
            (void)action;
            __strong typeof(weakSelf) s = weakSelf;
            __strong LNHostNode *b = weakBtn;
            if (!s || !b || !b.wire || !b.wire->slots[0]) return;
            [s emitNode:b slot:0 body:NULL length:0];
        }];
        act.enabled = btnNode.wire->slots[0];
        [ac addAction:act];
    }
    return ac;
}

- (void)presentModalNode:(LNHostNode *)modalNode {
    if (!modalNode || !modalNode.wire) return;
    if (modalNode.wire->kind == LN_KIND_SHEET) {
        UIViewController *vc = modalNode.modalNavVC;
        if (!vc) return;
        _presentedModalNode = modalNode;
        _presentedModalVC = vc;
        if (_navController.view.window) {
            [_navController presentViewController:vc animated:NO completion:nil];
        } else {
            __weak typeof(self) weakSelf = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) s = weakSelf;
                if (s && s->_presentedModalNode == modalNode && !vc.presentingViewController) {
                    [s->_navController presentViewController:vc animated:NO completion:nil];
                }
            });
        }
    } else if (modalNode.wire->kind == LN_KIND_ALERT) {
        UIAlertController *ac = [self buildAlertControllerForNode:modalNode];
        _presentedModalNode = modalNode;
        _presentedModalVC = ac;
        if (_navController.view.window) {
            [_navController presentViewController:ac animated:NO completion:nil];
        } else {
            __weak typeof(self) weakSelf = self;
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) s = weakSelf;
                if (s && s->_presentedModalNode == modalNode && !ac.presentingViewController) {
                    [s->_navController presentViewController:ac animated:NO completion:nil];
                }
            });
        }
    }
}

- (void)reconcileChromeAndModals {
    /* 1. Active visible screen drives navigation bar title & Back button */
    LNHostNode *activeScreen = [self findVisibleScreenInNode:_hostRoot];
    if (activeScreen && activeScreen.wire) {
        NSString *title = LNNSString(activeScreen.wire->props.screen.title);
        if (![_contentVC.navigationItem.title isEqualToString:title]) {
            _contentVC.navigationItem.title = title;
        }
        _navController.navigationBar.prefersLargeTitles = activeScreen.wire->props.screen.large_title;
        if (activeScreen.wire->slots[0]) {
            if (_activeBackScreen != activeScreen || !_contentVC.navigationItem.leftBarButtonItem) {
                UIBarButtonItem *back = [[UIBarButtonItem alloc] initWithTitle:@"Back"
                                                                         style:UIBarButtonItemStylePlain
                                                                        target:activeScreen
                                                                        action:@selector(onScreenBack)];
                back.accessibilityIdentifier = @"nav-back";
                _contentVC.navigationItem.leftBarButtonItem = back;
                _activeBackScreen = activeScreen;
            }
        } else {
            _contentVC.navigationItem.leftBarButtonItem = nil;
            _activeBackScreen = nil;
        }
    }

    /* 2. Active modal sheet / alert presentation */
    LNHostNode *desiredAlert = nil;
    LNHostNode *desiredSheet = nil;
    [self collectModalsInNode:_hostRoot outAlert:&desiredAlert outSheet:&desiredSheet];
    LNHostNode *desired = desiredAlert ?: desiredSheet;

    if (_presentedModalNode == desired && ((_presentedModalVC != nil) == (desired != nil))) {
        return;
    }

    UIViewController *oldVC = _presentedModalVC;
    _presentedModalNode = nil;
    _presentedModalVC = nil;

    if (oldVC && oldVC.presentingViewController) {
        __weak typeof(self) weakSelf = self;
        [oldVC dismissViewControllerAnimated:NO completion:^{
            __strong typeof(weakSelf) s = weakSelf;
            if (s && desired) {
                [s presentModalNode:desired];
            }
        }];
    } else if (desired) {
        [self presentModalNode:desired];
    }
}

- (void)handleSheetDidDismiss:(LNHostNode *)sheetNode {
    if (_presentedModalNode == sheetNode) {
        _presentedModalNode = nil;
        _presentedModalVC = nil;
    }
    if (sheetNode.wire && sheetNode.wire->slots[0]) {
        [self emitNode:sheetNode slot:0 body:NULL length:0];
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
        [self reconcileChromeAndModals];
    } else if (res.status == LN_STEP_PRESENT) {
        _currentFrame = res.frame;
        for (size_t i = 0; i < res.patches.count; i++) {
            [self applySinglePatch:&res.patches.items[i]];
        }
        [self reconcileChromeAndModals];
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

/* Capability, Timer & Subscription dispatch (`Out.ask`) */

- (void)replyCallId:(uint64_t)callId isOk:(BOOL)isOk errCode:(uint32_t)errCode payload:(NSData * _Nullable)payload {
    [self replyCallId:callId
                 isOk:isOk
              errCode:errCode
         payloadBytes:(const uint8_t *)payload.bytes
               length:(size_t)payload.length];
}

- (void)replyCallId:(uint64_t)callId isOk:(BOOL)isOk errCode:(uint32_t)errCode
       payloadBytes:(const uint8_t *)data length:(size_t)len {
    if (_handle == 0 || !_backend.reply_cap_fn) return;
    size_t outLen = 0;
    uint8_t *resp = _backend.reply_cap_fn(_handle, callId, isOk ? 1 : 0, errCode, data, len, &outLen);
    if (resp) {
        [self handleStepResultBytes:resp length:outLen];
        free(resp);
    }
    [self drainPendingAsks];
}

- (void)emitSubId:(uint64_t)subId payload:(NSData *)payload {
    if (_handle == 0 || !_backend.emit_sub_fn) return;
    if (![_activeSubs containsObject:@(subId)]) return;
    size_t outLen = 0;
    uint8_t *resp = _backend.emit_sub_fn(_handle, subId, (const uint8_t *)payload.bytes, (size_t)payload.length, &outLen);
    if (resp) {
        [self handleStepResultBytes:resp length:outLen];
        free(resp);
    }
    [self drainPendingAsks];
}

- (void)fireTimerId:(uint64_t)timerId {
    [_timers removeObjectForKey:@(timerId)];
    if (_handle == 0 || !_backend.fire_timer_fn) return;
    size_t outLen = 0;
    uint8_t *resp = _backend.fire_timer_fn(_handle, timerId, &outLen);
    if (resp) {
        [self handleStepResultBytes:resp length:outLen];
        free(resp);
    }
    [self drainPendingAsks];
}

- (void)scheduleTimerId:(uint64_t)timerId delayMs:(uint64_t)ms {
    NSNumber *key = @(timerId);
    dispatch_source_t existing = _timers[key];
    if (existing) {
        dispatch_source_cancel(existing);
        [_timers removeObjectForKey:key];
    }
    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    uint64_t nsec = ms * NSEC_PER_MSEC;
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)nsec), DISPATCH_TIME_FOREVER, 5 * NSEC_PER_MSEC);
    __weak typeof(self) weakSelf = self;
    dispatch_source_set_event_handler(timer, ^{
        __strong typeof(weakSelf) s = weakSelf;
        if (!s) return;
        dispatch_source_cancel(timer);
        [s fireTimerId:timerId];
    });
    _timers[key] = timer;
    dispatch_resume(timer);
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

    id<LNAppleHostDelegate> del = self.delegate;
    for (size_t i = 0; i < asks.count; i++) {
        const LNAsk *a = &asks.items[i];
        if (a->tag == LN_ASK_TIMER) {
            [self scheduleTimerId:a->id delayMs:a->extra];
        } else if (a->tag == LN_ASK_STOP) {
            NSNumber *key = @(a->id);
            dispatch_source_t t = _timers[key];
            if (t) {
                dispatch_source_cancel(t);
                [_timers removeObjectForKey:key];
            }
            [_activeSubs removeObject:key];
            if (del && [del respondsToSelector:@selector(lnHost:stopId:)]) {
                [del lnHost:self stopId:a->id];
            }
        } else if (a->tag == LN_ASK_LISTEN) {
            [_activeSubs addObject:@(a->id)];
            NSData *reqData = (a->bytes && a->bytes_len > 0)
                ? [NSData dataWithBytes:a->bytes length:a->bytes_len]
                : [NSData data];
            if (del && [del respondsToSelector:@selector(lnHost:startListenId:cap:request:)]) {
                [del lnHost:self startListenId:a->id cap:a->cap request:reqData];
            }
        } else if (a->tag == LN_ASK_CALL) {
            NSData *reqData = (a->bytes && a->bytes_len > 0)
                ? [NSData dataWithBytes:a->bytes length:a->bytes_len]
                : [NSData data];
            if (del && [del respondsToSelector:@selector(lnHost:handleCallId:cap:request:)] &&
                [del lnHost:self handleCallId:a->id cap:a->cap request:reqData]) {
                continue;
            }
            if (a->cap == kLNCapOpenUrl) {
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
                            [strongSelf replyCallId:callId isOk:YES errCode:0 payloadBytes:&respByte length:1];
                        });
                    }];
                } else {
                    free(urlStr.data);
                    [self replyCallId:a->id isOk:NO errCode:0xE001 payloadBytes:NULL length:0];
                }
            } else if (a->cap == kLNCapClipboardGet) {
                NSString *clip = [UIPasteboard generalPasteboard].string ?: @"";
                NSData *utf8 = [clip dataUsingEncoding:NSUTF8StringEncoding];
                LNBuf b;
                ln_buf_init(&b);
                ln_put_str(&b, (const char *)utf8.bytes, (size_t)utf8.length);
                [self replyCallId:a->id isOk:YES errCode:0 payloadBytes:b.data length:b.len];
                ln_buf_free(&b);
            } else {
                [self replyCallId:a->id isOk:NO errCode:0xE002 payloadBytes:NULL length:0];
            }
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
