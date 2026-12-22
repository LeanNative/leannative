#ifndef LN_APPLE_HOST_H
#define LN_APPLE_HOST_H

#import <UIKit/UIKit.h>
#include "LNWire.h"

NS_ASSUME_NONNULL_BEGIN

@class LNAppleHost;

/**
 * Optional delegate hooks for capabilities (such as `Caps.openUrl`), making
 * host effects cleanly mockable in XCTest / headless tests.
 */
@protocol LNAppleHostDelegate <NSObject>
@optional
- (void)lnHost:(LNAppleHost *)host
       openURL:(NSURL *)url
    completion:(void (^)(BOOL opened))completion;
@end

/**
 * Thin UIKit / Mac Catalyst patch-applier host for LeanNative `LN.Render`.
 * Zero Swift: decodes canonical `Patch UI` bytes, mutates native views in place,
 * emits canonical `Event` bytes back to Lean `Rt.step`, redraws on `Out.reject`,
 * and dispatches `Out.ask` capability requests.
 */
@interface LNAppleHost : NSObject

@property (nonatomic, weak, nullable) id<LNAppleHostDelegate> delegate;
@property (nonatomic, readonly) UINavigationController *rootViewController;
@property (nonatomic, readonly) uint64_t currentFrame;
@property (nonatomic, readonly) uint64_t rejectCount;

- (instancetype)initWithBackend:(LNHostBackend)backend NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/** Boot the Lean session and apply the initial root tree. */
- (void)startWithWidth:(uint32_t)width dark:(BOOL)dark;

/** Notify Lean of a viewport width or appearance change. */
- (void)updateEnvWidth:(uint32_t)width dark:(BOOL)dark;

/** Shut down and free the Lean session handle. */
- (void)stop;

@end

NS_ASSUME_NONNULL_END

#endif /* LN_APPLE_HOST_H */
