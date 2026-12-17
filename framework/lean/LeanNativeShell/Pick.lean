import LeanNativeShell.ObjC

/-! # LeanNativeShell.Pick: `LNPick`, in `LNCapabilities.m`

A file or a picture the person chooses (`pick.files`, `pick.photos`), in the system's own sheet. What is chosen is all the
app gets: neither sheet needs a permission, and the app never sees the rest. Each is copied into the app's temporary folder,
in a folder of its own, and is the app's to delete.

A picture can be made smaller on the way (`largest`, the pixels of its longer side). It is then a JPEG with nothing in it but
the picture: a photo's file says where it was taken. -/

namespace LeanNativeShell

set_option maxRecDepth 8000 in
def pickClass : List Stmt := ("/// `pick.*`: one sheet at a time, and an answer for each, also when the person closes it.
@interface LNPick : NSObject <UIDocumentPickerDelegate, PHPickerViewControllerDelegate, UIAdaptivePresentationControllerDelegate>
+ (instancetype)shared;
- (void)files:(NSDictionary *)args answer:(void (^)(NSDictionary *))answer;
- (void)photos:(NSDictionary *)args answer:(void (^)(NSDictionary *))answer;
@end

@implementation LNPick {
    void (^_answer)(NSDictionary *);
    CGFloat _largest;
}

+ (instancetype)shared {
    static LNPick *pick;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ pick = [LNPick new]; });
    return pick;
}

+ (nullable UIViewController *)top {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class] || scene.activationState == UISceneActivationStateUnattached) continue;
        UIViewController *vc = ((UIWindowScene *)scene).keyWindow.rootViewController;
        while (vc.presentedViewController && !vc.presentedViewController.isBeingDismissed) vc = vc.presentedViewController;
        if (vc) return vc;
    }
    return nil;
}

- (void)end:(NSDictionary *)result {
    void (^answer)(NSDictionary *) = _answer;
    _answer = nil;
    if (answer) answer(result);
}

/// A file of the person's, copied to a folder of its own in the app's temporary folder.
+ (nullable NSDictionary *)take:(NSURL *)url name:(nullable NSString *)name {
    NSURL *folder = [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:[@\"picked-\" stringByAppendingString:NSUUID.UUID.UUIDString] isDirectory:YES];
    if (![NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil]) return nil;
    NSURL *to = [folder URLByAppendingPathComponent:(name.length ? name : url.lastPathComponent).lastPathComponent];
    if (![NSFileManager.defaultManager copyItemAtURL:url toURL:to error:nil]) return nil;
    NSNumber *size = nil, *directory = nil;
    [to getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
    [to getResourceValue:&directory forKey:NSURLIsDirectoryKey error:nil];
    // a document that is a folder (a .pages of old) cannot go where a file goes
    if (!size || directory.boolValue) { [NSFileManager.defaultManager removeItemAtURL:folder error:nil]; return nil; }
    NSString *type = [UTType typeWithFilenameExtension:to.pathExtension].preferredMIMEType;
    return @{@\"path\": to.path, @\"name\": to.lastPathComponent, @\"type\": type ?: @\"application/octet-stream\", @\"bytes\": size};
}

/// A picture as a JPEG whose longer side has at most `largest` pixels, upright, with nothing said about it.
+ (nullable NSDictionary *)picture:(NSURL *)url name:(NSString *)name largest:(CGFloat)largest {
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!source) return nil;
    NSDictionary *how = @{(__bridge id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (__bridge id)kCGImageSourceCreateThumbnailWithTransform: @YES,
                          (__bridge id)kCGImageSourceThumbnailMaxPixelSize: @(largest)};
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)how);
    CFRelease(source);
    if (!image) return nil;
    NSData *jpeg = UIImageJPEGRepresentation([UIImage imageWithCGImage:image], 0.8);
    CGImageRelease(image);
    NSURL *small = [NSFileManager.defaultManager.temporaryDirectory URLByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@\"jpg\"]];
    if (![jpeg writeToURL:small atomically:YES]) return nil;
    NSDictionary *taken = [self take:small name:[(name.length ? name : @\"photo\") stringByAppendingPathExtension:@\"jpg\"]];
    [NSFileManager.defaultManager removeItemAtURL:small error:nil];
    return taken;
}

/// Whether a sheet can be shown now. A Debug build started with LEANNATIVE_PICK shows none and takes that file: the
/// system's sheets are other processes, which a test cannot tap.
- (BOOL)begin:(void (^)(NSDictionary *))answer {
    if (_answer) { answer(@{@\"error\": @\"busy\"}); return NO; }
#if DEBUG
    NSString *file = NSProcessInfo.processInfo.environment[@\"LEANNATIVE_PICK\"];
    if (file.length) {
        NSDictionary *one = [LNPick take:[NSURL fileURLWithPath:file] name:nil];
        answer(@{@\"files\": one ? @[one] : @[], @\"failed\": @(one ? 0 : 1)});
        return NO;
    }
#endif
    if (![LNPick top]) { answer(@{@\"error\": @\"no-window\"}); return NO; }
    _answer = [answer copy];
    return YES;
}

- (void)show:(UIViewController *)sheet {
    UIViewController *top = [LNPick top];
    // on an iPad and a Mac it is a window of its own, not a popover that needs a place to point at
    if (sheet.modalPresentationStyle == UIModalPresentationPopover) sheet.modalPresentationStyle = UIModalPresentationFormSheet;
    [top presentViewController:sheet animated:YES completion:nil];
    sheet.presentationController.delegate = self;
}

- (void)files:(NSDictionary *)args answer:(void (^)(NSDictionary *))answer {
    if (![self begin:answer]) return;
    UIDocumentPickerViewController *sheet = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeItem] asCopy:YES];
    sheet.allowsMultipleSelection = [LNArgNumber(args, @\"most\") integerValue] != 1;
    sheet.delegate = self;
    [self show:sheet];
}

- (void)photos:(NSDictionary *)args answer:(void (^)(NSDictionary *))answer {
    if (![self begin:answer]) return;
    _largest = LNArgNumber(args, @\"largest\").doubleValue;
    PHPickerConfiguration *config = [PHPickerConfiguration new];
    config.filter = PHPickerFilter.imagesFilter;
    config.selectionLimit = MAX(0, [LNArgNumber(args, @\"most\") integerValue]);
    PHPickerViewController *sheet = [[PHPickerViewController alloc] initWithConfiguration:config];
    sheet.delegate = self;
    [self show:sheet];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSMutableArray *files = [NSMutableArray array];
    for (NSURL *url in urls) {
        NSDictionary *one = [LNPick take:url name:nil];
        if (one) [files addObject:one];
    }
    [self end:@{@\"files\": files, @\"failed\": @(urls.count - files.count)}];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller { [self end:@{@\"files\": @[], @\"failed\": @0}]; }
- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController { [self end:@{@\"files\": @[], @\"failed\": @0}]; }

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    [picker dismissViewControllerAnimated:YES completion:nil];
    NSMutableArray *files = [NSMutableArray array];
    for (NSUInteger i = 0; i < results.count; i++) [files addObject:NSNull.null];
    CGFloat largest = _largest;
    dispatch_group_t all = dispatch_group_create();
    for (NSUInteger i = 0; i < results.count; i++) {
        NSItemProvider *item = results[i].itemProvider;
        dispatch_group_enter(all);
        // the file is there only until this block returns
        [item loadFileRepresentationForTypeIdentifier:UTTypeImage.identifier completionHandler:^(NSURL *url, NSError *error) {
            NSDictionary *one = !url ? nil : largest > 0 ? [LNPick picture:url name:item.suggestedName largest:largest] : [LNPick take:url name:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (one) files[i] = one;
                dispatch_group_leave(all);
            });
        }];
    }
    dispatch_group_notify(all, dispatch_get_main_queue(), ^{
        NSUInteger asked = files.count;
        [files removeObjectIdenticalTo:NSNull.null];
        [self end:@{@\"files\": files, @\"failed\": @(asked - files.count)}];
    });
}
@end".splitOn "\n").map fun l => if l.isEmpty then .blank else if l.startsWith "#" then .pp l else .l l

end LeanNativeShell
