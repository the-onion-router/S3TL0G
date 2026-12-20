#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

/// フックを導入する。すべて張り終えたら YES、まだクラスが揃っていなければ NO。
BOOL SLGInstallHooks(void);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
