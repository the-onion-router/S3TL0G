objc
#import "SLGHooks.h"
#import "SLGUI.h"
#import <objc/runtime.h>
#import <UIKit/UIKit.h>

#ifndef SLG_DEBUG
#define SLG_DEBUG 0
#endif
#define SLGLog(fmt, ...) do { if (SLG_DEBUG) NSLog(@"[SetlogMedia] " fmt, ##__VA_ARGS__); } while (0)

static IMP SLGOrigViewDidAppear;
static IMP SLGOrigViewDidLayout;
static IMP SLGOrigViewWillDisappear;

static void SLGViewDidAppear(UIViewController *self, SEL _cmd, BOOL animated) {
if (SLGOrigViewDidAppear) ((void (*)(id, SEL, BOOL))SLGOrigViewDidAppear)(self, _cmd, animated);
[[SLGUI shared] attachToViewController:self];
}

static void SLGViewDidLayout(UIViewController *self, SEL _cmd) {
if (SLGOrigViewDidLayout) ((void (*)(id, SEL))SLGOrigViewDidLayout)(self, _cmd);
[[SLGUI shared] layoutForViewController:self];
}

static void SLGViewWillDisappear(UIViewController *self, SEL _cmd, BOOL animated) {
[[SLGUI shared] detachFromViewController:self];
if (SLGOrigViewWillDisappear) ((void (*)(id, SEL, BOOL))SLGOrigViewWillDisappear)(self, _cmd, animated);
}

static void SLGInstallGUIHooks(void) {
Method m;

m = class_getInstanceMethod([UIViewController class], @selector(viewDidAppear:));
if (m) {
SLGOrigViewDidAppear = method_getImplementation(m);
method_setImplementation(m, (IMP)SLGViewDidAppear);
}

m = class_getInstanceMethod([UIViewController class], @selector(viewDidLayoutSubviews));
if (m) {
SLGOrigViewDidLayout = method_getImplementation(m);
method_setImplementation(m, (IMP)SLGViewDidLayout);
}

m = class_getInstanceMethod([UIViewController class], @selector(viewWillDisappear:));
if (m) {
SLGOrigViewWillDisappear = method_getImplementation(m);
method_setImplementation(m, (IMP)SLGViewWillDisappear);
}

SLGLog(@"GUI hooks installed");
}

__attribute__((constructor))
static void SetlogMediaInit(void) {
@autoreleasepool {
SLGInstallHooks();
SLGInstallGUIHooks();
SLGLog(@"hooks installed");
}
}
