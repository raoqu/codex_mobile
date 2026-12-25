#import <XCTest/XCTest.h>

#if TARGET_OS_SIMULATOR
// XCTest's swipeLeft only sends one finger. Use the simulator test runner's
// pointer paths for two concurrent contacts, never linked into either app.
@interface NSObject (SimulatorTouches)
+ (instancetype)sharedSession;
- (instancetype)initWithName:(NSString *)name interfaceOrientation:(NSInteger)orientation;
- (instancetype)initForTouchAtPoint:(CGPoint)point offset:(NSTimeInterval)offset;
- (void)moveToPoint:(CGPoint)point atOffset:(NSTimeInterval)offset;
- (void)liftUpAtOffset:(NSTimeInterval)offset;
- (void)addPointerEventPath:(id)path;
- (void)synthesizeEvent:(id)event completion:(void (^)(BOOL, NSError *))completion;
@end

@interface CycleHostTests : XCTestCase
@end

@implementation CycleHostTests
- (void)swipe:(XCUIApplication *)app {
    CGRect screen = app.frame;
    id record = [[NSClassFromString(@"XCSynthesizedEventRecord") alloc]
                 initWithName:@"Two finger swipe" interfaceOrientation:1];
    for (int i = 0; i < 2; i++) {
        CGPoint start = CGPointMake(CGRectGetWidth(screen) * 0.8, CGRectGetMidY(screen) + (i ? 42 : -42));
        id path = [[NSClassFromString(@"XCPointerEventPath") alloc] initForTouchAtPoint:start offset:0];
        // Both fingers are down. Let one lead the other slightly as they move.
        NSTimeInterval delay = i * 0.03;
        for (int step = 1; step <= 12; step++) {
            CGPoint point = CGPointMake(start.x - CGRectGetWidth(screen) * step / 20, start.y);
            [path moveToPoint:point atOffset:delay + 0.02 * step];
        }
        [path liftUpAtOffset:delay + 0.25];
        [record addPointerEventPath:path];
    }
    id runner = [NSClassFromString(@"XCTRunnerDaemonSession") sharedSession];
    XCTAssertTrue([runner respondsToSelector:@selector(synthesizeEvent:completion:)]);
    XCTestExpectation *done = [self expectationWithDescription:@"Both fingers lifted"];
    [runner synthesizeEvent:record completion:^(BOOL ok, NSError *error) {
        XCTAssertTrue(ok, @"%@", error);
        [done fulfill];
    }];
    [self waitForExpectationsWithTimeout:4 handler:nil];
}

- (void)testCycle {
    self.continueAfterFailure = NO;
    XCUIApplication *app = [XCUIApplication new];
    [app launch];
    XCTAssertTrue([app.staticTexts[@"UI 验证"] waitForExistenceWithTimeout:10]);
    [self swipe:app];
    XCUIElement *toast = app.staticTexts[@"host-toast"];
    XCTAssertTrue(toast.exists);
    XCTAssertEqualObjects(toast.label, @"Notebook");
    XCTAttachment *shot = [XCTAttachment attachmentWithScreenshot:XCUIScreen.mainScreen.screenshot];
    shot.name = @"swipe-toast";
    shot.lifetime = XCTAttachmentLifetimeKeepAlways;
    [self addAttachment:shot];
    XCTAssertEqualWithAccuracy(CGRectGetMidX(toast.frame), CGRectGetMidX(app.frame), 2);
    XCTAssertEqualWithAccuracy(CGRectGetMidY(toast.frame), CGRectGetMidY(app.frame), 24);
    XCTAssertTrue(app.buttons[@"项目"].selected);
    XCTAssertTrue([app.buttons[@"sample 项目菜单"] waitForExistenceWithTimeout:6]);
    XCTAssertTrue([toast waitForNonExistenceWithTimeout:4]);
    XCTAssertTrue([app.buttons[@"连接设置"].value hasPrefix:@"Notebook"]);
    [app swipeLeft];
    XCTAssertTrue(app.buttons[@"会话"].selected);
    XCTAssertFalse(toast.exists);
    [self swipe:app];
    XCTAssertEqualObjects(toast.label, @"Studio");
    XCTAssertTrue([app.staticTexts[@"当前任务(2)"] waitForExistenceWithTimeout:6]);
    XCTAssertTrue(app.buttons[@"会话"].selected);
    [app swipeLeft];
    XCTAssertTrue(app.buttons[@"设置"].selected);
    [self swipe:app];
    XCTAssertEqualObjects(toast.label, @"Notebook");
    XCTAssertTrue(app.buttons[@"设置"].selected);
    XCTAssertTrue([app.buttons[@"weekly-quota"] waitForExistenceWithTimeout:6]);
    XCTAssertTrue([app.buttons[@"weekly-quota"].value hasPrefix:@"0%"]);
    [self swipe:app];
    XCTAssertEqualObjects(toast.label, @"Studio");
    XCTAssertTrue([app.buttons[@"weekly-quota"] waitForExistenceWithTimeout:6]);
    XCTAssertTrue([app.buttons[@"weekly-quota"].value hasPrefix:@"61%"]);
    XCTAssertTrue(app.buttons[@"设置"].selected);
    XCTAssertTrue([toast waitForNonExistenceWithTimeout:4]);
}
@end
#endif
