#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
BOOL CMAssessmentAvailable(void);
id _Nullable CMApplyVisibility(NSArray<NSString *> *bundles, NSArray<NSNumber *> *items, void (^completion)(NSError *_Nullable));
void CMClearVisibility(id _Nullable assertion);
NS_ASSUME_NONNULL_END
