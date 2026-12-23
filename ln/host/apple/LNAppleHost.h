#ifndef LN_APPLE_HOST_H
#define LN_APPLE_HOST_H

#import <UIKit/UIKit.h>
#include "LNWire.h"

NS_ASSUME_NONNULL_BEGIN

@class LNAppleHost;

/**
 * Delegate hooks for host capabilities (`Out.ask`), allowing apps to plug in
 * CoreBluetooth, LocalAuthentication, Keychain, probes, or deterministic test mocks
 * without coupling `LNAppleHost` to optional Apple frameworks.
 */
@protocol LNAppleHostDelegate <NSObject>
@optional
- (void)lnHost:(LNAppleHost *)host
       openURL:(NSURL *)url
    completion:(void (^)(BOOL opened))completion;

/** Return YES if the delegate accepted this one-shot `Ask.call` and will call `replyCallId:...`. */
- (BOOL)lnHost:(LNAppleHost *)host
  handleCallId:(uint64_t)callId
           cap:(uint64_t)capId
       request:(NSData *)request;

/** Return YES if the delegate accepted this standing `Ask.listen` and will call `emitSubId:...`. */
- (BOOL)lnHost:(LNAppleHost *)host
 startListenId:(uint64_t)subId
           cap:(uint64_t)capId
       request:(NSData *)request;

/** Called when Lean emits `Ask.stop` for a previously started timer, call, or subscription. */
- (void)lnHost:(LNAppleHost *)host stopId:(uint64_t)askId;
@end

/**
 * Thin UIKit / Mac Catalyst patch-applier host for LeanNative `LN.Render`.
 * Zero Swift: decodes canonical `Patch UI` bytes, mutates native views in place,
 * emits canonical `Event` bytes back to Lean `Rt.step`, redraws on `Out.reject`,
 * schedules `Ask.timer`, and dispatches `Ask.{call,listen,stop}` capabilities.
 */
@interface LNAppleHost : NSObject

@property (nonatomic, weak, nullable) id<LNAppleHostDelegate> delegate;
@property (nonatomic, readonly) UINavigationController *rootViewController;
@property (nonatomic, readonly) uint64_t currentFrame;
@property (nonatomic, readonly) uint64_t rejectCount;
@property (nonatomic, readonly) uint32_t viewportWidth;

- (instancetype)initWithBackend:(LNHostBackend)backend NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/** Boot the Lean session and apply the initial root tree. */
- (void)startWithWidth:(uint32_t)width dark:(BOOL)dark;

/** Notify Lean of a viewport width or appearance change. */
- (void)updateEnvWidth:(uint32_t)width dark:(BOOL)dark;

/** Reply to a pending capability call (`Ask.call`). Must be called on the main thread. */
- (void)replyCallId:(uint64_t)callId
               isOk:(BOOL)isOk
            errCode:(uint32_t)errCode
            payload:(nullable NSData *)payload;

/** Deliver one payload frame to an active standing subscription (`Ask.listen`). Must be called on the main thread. */
- (void)emitSubId:(uint64_t)subId payload:(NSData *)payload;

/** Shut down and free the Lean session handle. */
- (void)stop;

@end

NS_ASSUME_NONNULL_END

#endif /* LN_APPLE_HOST_H */
