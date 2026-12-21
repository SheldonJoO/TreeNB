//
//  TreeNBWidgetHook.mm
//  TreeNB
//
//  两套 widget 区分对待：
//   全透版 treeClearWidget → 强制 Clear 模式，与主屏外观完全脱钩，永远纯全透。
//   跟随版 treeLaunchWidget → 只放开背景可移除(removable)+transparent，不钉 Clear，
//     跟随主屏面板外观（=440 包"正常透"的写法）。
//
//  原理：swizzle WidgetKit 私有的 WidgetExtensionXPCServer.ExportedObject 的
//  getAllCurrentDescriptorsWithCompletion:，在 descriptor 重建时把目标 kind 的
//  CHSMutableWidgetDescriptor 标记为 transparent + preferredBackgroundStyle=0x1(Clear)。
//
//  来源与授权：
//    - 原始实现 Jinwoo Kim (pookjw) / ClearAndBlurredWidgets, StackOverflow q/68718989
//    - iOS27 崩溃加固来自 garethng PR#6 (fix/widget-descriptor-hook-safety):
//      所有私有类/selector/decoder 判空，raw objc_msgSend 初始化换成正规
//      [[Class alloc] initWithCoder:]，只有真改到目标才重建，失败一律回退原结果，
//      +load 主队列延迟重试 swizzle。
//
//  注意：本文件使用 MRC（手动 retain/release），必须在工程里对此文件关闭 ARC
//  （-fno-objc-arc）。这是私有 API，仅用于侧载，不可上架 App Store。
//

#import "TreeNBWidgetHook.h"
#import <dispatch/dispatch.h>
#import <objc/message.h>
#import <objc/runtime.h>

// 两套 widget 的 kind：
//   全透版 → 钉 removable + transparent + preferredStyle=0x1(Clear)，纯全透。
//   跟随版 → 只钉 removable + transparent，不钉 Clear，跟随主屏面板（440 包写法）。
// 其它 widget 原样返回。
static NSString * const kTreeNBClearWidgetKind = @"com.openssai.app.treeClearWidget";
static NSString * const kTreeNBLaunchWidgetKind = @"com.openssai.app.treeLaunchWidget.v2";

@interface TNBDescriptorFetchResult : NSObject <NSSecureCoding> {
    NSArray *_activityDescriptors;
    NSArray *_controlDescriptors;
    NSArray *_widgetDescriptors;
    BOOL _didPatchTarget;
}
@property(nonatomic, readonly) BOOL didPatchTarget;
@end

@implementation TNBDescriptorFetchResult

+ (BOOL)supportsSecureCoding { return YES; }
- (BOOL)didPatchTarget { return _didPatchTarget; }

- (instancetype)initWithCoder:(NSCoder *)coder {
    if (self = [super init]) {
        // 每个私有类都判空——iOS 版本间这些类可能被改名/移除。
        Class baseDescriptorClass = objc_lookUpClass("CHSBaseDescriptor");
        Class controlDescriptorClass = objc_lookUpClass("CHSControlDescriptor");
        Class widgetDescriptorClass = objc_lookUpClass("CHSWidgetDescriptor");
        NSSet *activityClasses = baseDescriptorClass
            ? [NSSet setWithObjects:NSArray.class, baseDescriptorClass, nil]
            : [NSSet setWithObject:NSArray.class];
        NSSet *controlClasses = controlDescriptorClass
            ? [NSSet setWithObjects:NSArray.class, controlDescriptorClass, nil]
            : [NSSet setWithObject:NSArray.class];
        NSSet *widgetClasses = widgetDescriptorClass
            ? [NSSet setWithObjects:NSArray.class, widgetDescriptorClass, nil]
            : [NSSet setWithObject:NSArray.class];

        NSArray *activityDescriptors = [coder decodeObjectOfClasses:activityClasses
                                                              forKey:@"activityDescriptors"];
        NSArray *controlDescriptors = [coder decodeObjectOfClasses:controlClasses
                                                             forKey:@"controlDescriptors"];
        NSArray *widgetDescriptors = [coder decodeObjectOfClasses:widgetClasses
                                                            forKey:@"widgetDescriptors"];

        NSMutableArray *newWidgetDescriptors =
            [[NSMutableArray alloc] initWithCapacity:widgetDescriptors.count];

        for (id widgetDescriptor in widgetDescriptors) {
            NSString *kind = reinterpret_cast<id (*)(id, SEL)>(objc_msgSend)(
                widgetDescriptor, sel_registerName("kind"));

            // 判断是不是我们自己的 widget，以及是哪种。
            BOOL isClear = [kind isEqualToString:kTreeNBClearWidgetKind];
            BOOL isLaunch = [kind isEqualToString:kTreeNBLaunchWidgetKind];
            if (!isClear && !isLaunch) {
                // 其它 widget 一律原样。
                [newWidgetDescriptors addObject:widgetDescriptor];
                continue;
            }

            id mutableWidgetDescriptor = [widgetDescriptor mutableCopy];
            SEL removableSelector = sel_registerName("setBackgroundRemovable:");
            SEL transparentSelector = sel_registerName("setTransparent:");
            SEL preferredStyleSelector = sel_registerName("setPreferredBackgroundStyle:");
            // 两套都要 removable + transparent；preferredStyle 只有全透版需要。
            BOOL supportsPatch = mutableWidgetDescriptor
                && [mutableWidgetDescriptor respondsToSelector:removableSelector]
                && [mutableWidgetDescriptor respondsToSelector:transparentSelector];
            if (isClear) {
                supportsPatch = supportsPatch
                    && [mutableWidgetDescriptor respondsToSelector:preferredStyleSelector];
            }
            if (!supportsPatch) {
                // 私有 selector 不在 → 回退原 descriptor，绝不继续走重建路径。
                [newWidgetDescriptors addObject:widgetDescriptor];
                [mutableWidgetDescriptor release];
                continue;
            }

            // 两套都放开背景可移除 + 透明。
            reinterpret_cast<void (*)(id, SEL, BOOL)>(objc_msgSend)(
                mutableWidgetDescriptor, removableSelector, YES);
            reinterpret_cast<void (*)(id, SEL, BOOL)>(objc_msgSend)(
                mutableWidgetDescriptor, transparentSelector, YES);
            if (isClear) {
                // 只有全透版钉 0x1 = Clear → 系统按浅色透明/深色透明渲染，跟主屏脱钩。
                // 跟随版不钉 Clear，保留系统按面板外观渲染的能力（440 包写法）。
                reinterpret_cast<void (*)(id, SEL, NSUInteger)>(objc_msgSend)(
                    mutableWidgetDescriptor, preferredStyleSelector, 0x1);
            }
            [newWidgetDescriptors addObject:mutableWidgetDescriptor];
            [mutableWidgetDescriptor release];
            _didPatchTarget = YES;
        }

        _widgetDescriptors = [newWidgetDescriptors copy];
        [newWidgetDescriptors release];
        _controlDescriptors = [controlDescriptors retain];
        _activityDescriptors = [activityDescriptors retain];
    }
    return self;
}

- (void)dealloc {
    [_activityDescriptors release];
    [_controlDescriptors release];
    [_widgetDescriptors release];
    [super dealloc];
}

- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:_activityDescriptors forKey:@"activityDescriptors"];
    [coder encodeObject:_controlDescriptors forKey:@"controlDescriptors"];
    [coder encodeObject:_widgetDescriptors forKey:@"widgetDescriptors"];
}

@end

namespace tnb_widget_hook {
    namespace getAllCurrentDescriptorsWithCompletion {
        void (*original)(id, SEL, id);

        void custom(id self, SEL _cmd, void (^completion)(id fetchResult)) {
            original(self, _cmd, ^(id fetchResult_1) {
                // 入口判空：任何一步失败都回退原始结果，保证 widget 不崩。
                if (!fetchResult_1 || ![fetchResult_1 respondsToSelector:@selector(encodeWithCoder:)]) {
                    completion(fetchResult_1);
                    return;
                }

                NSError * _Nullable error = nil;

                NSKeyedArchiver *archiver_1 = [[NSKeyedArchiver alloc] initRequiringSecureCoding:YES];
                [fetchResult_1 encodeWithCoder:archiver_1];
                NSData *encodedData_1 = archiver_1.encodedData;
                [archiver_1 release];

                NSKeyedUnarchiver *unarchiver_1 =
                    [[NSKeyedUnarchiver alloc] initForReadingFromData:encodedData_1 error:&error];
                if (error != nil || unarchiver_1 == nil) {
                    completion(fetchResult_1);
                    [unarchiver_1 release];
                    return;
                }

                TNBDescriptorFetchResult *fetchResult_2 =
                    [[TNBDescriptorFetchResult alloc] initWithCoder:unarchiver_1];
                [unarchiver_1 release];
                // 没真改到目标 → 不重建，直接回退原结果（避免无谓的 EXC_BAD_ACCESS 风险）。
                if (fetchResult_2 == nil || !fetchResult_2.didPatchTarget) {
                    [fetchResult_2 release];
                    completion(fetchResult_1);
                    return;
                }

                NSKeyedArchiver *archiver_2 = [[NSKeyedArchiver alloc] initRequiringSecureCoding:YES];
                [fetchResult_2 encodeWithCoder:archiver_2];
                [fetchResult_2 release];
                NSData *encodedData_2 = archiver_2.encodedData;
                [archiver_2 release];

                error = nil;
                NSKeyedUnarchiver *unarchiver_3 =
                    [[NSKeyedUnarchiver alloc] initForReadingFromData:encodedData_2 error:&error];
                Class descriptorFetchResultClass = objc_lookUpClass("_TtC9WidgetKit21DescriptorFetchResult");
                if (error != nil || unarchiver_3 == nil || descriptorFetchResultClass == nil) {
                    [unarchiver_3 release];
                    completion(fetchResult_1);
                    return;
                }

                // 正规初始化器调用（遵守 ARC ownership 约定），避免 raw objc_msgSend
                // 在 iOS27 上触发 objc_release 的 EXC_BAD_ACCESS。
                id fetchResult_3 = [[descriptorFetchResultClass alloc] initWithCoder:unarchiver_3];
                [unarchiver_3 release];
                if (fetchResult_3 == nil) {
                    completion(fetchResult_1);
                    return;
                }

                completion(fetchResult_3);
                [fetchResult_3 release];
            });
        }

        void swizzle() {
            if (original != nil) return;  // 幂等，防重复 swizzle。

            Class exportedObject =
                objc_lookUpClass("_TtCC9WidgetKit24WidgetExtensionXPCServer14ExportedObject");
            Method method = class_getInstanceMethod(
                exportedObject, sel_registerName("getAllCurrentDescriptorsWithCompletion:"));
            if (method == nil) return;  // 类/方法不存在 → 静默跳过，不崩。

            original = reinterpret_cast<decltype(original)>(method_getImplementation(method));
            method_setImplementation(method, reinterpret_cast<IMP>(custom));
        }
    }
}

@implementation TreeNBWidgetHook

+ (void)load {
    tnb_widget_hook::getAllCurrentDescriptorsWithCompletion::swizzle();
    // +load 时私有类可能还没就绪，主队列再试一次（PR#6 加固）。
    dispatch_async(dispatch_get_main_queue(), ^{
        tnb_widget_hook::getAllCurrentDescriptorsWithCompletion::swizzle();
    });
}

@end
