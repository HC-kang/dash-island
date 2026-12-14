// Standalone renderer for the synthetic fixture exported by MemoryCycles.
// No SwiftUI, live accounts, credentials, network access or application timers.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <libproc.h>

static NSColor *rgb(unsigned hex) {
    return [NSColor colorWithSRGBRed:((hex >> 16) & 255) / 255.0
                             green:((hex >> 8) & 255) / 255.0 blue:(hex & 255) / 255.0 alpha:1];
}

static void label(NSString *value, CGFloat x, CGFloat y, CGFloat width,
                  CGFloat size, CGFloat weight, unsigned color) {
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.alignment = NSTextAlignmentCenter;
    style.lineBreakMode = NSLineBreakByTruncatingTail;
    [value drawInRect:NSMakeRect(x - width / 2, y, width, ceil(size * 1.55))
        withAttributes:@{ NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:size weight:weight],
                          NSForegroundColorAttributeName: rgb(color), NSParagraphStyleAttributeName: style }];
}

static void disk(CGContextRef c, CGFloat x, CGFloat y, CGFloat r, unsigned tint) {
    CGContextSetFillColorWithColor(c, rgb(tint).CGColor);
    CGContextFillEllipseInRect(c, CGRectMake(x-r, y-r, 2*r, 2*r));
}

static void line(CGContextRef c, double radians, double from, double to, double width, unsigned color) {
    double dx = cos(radians), dy = sin(radians);
    CGContextSetStrokeColorWithColor(c, rgb(color).CGColor);
    CGContextSetLineWidth(c, width);
    CGContextMoveToPoint(c, dx*from, dy*from);
    CGContextAddLineToPoint(c, dx*to, dy*to);
    CGContextStrokePath(c);
}

static void dial(CGContextRef c, NSDictionary *card, unsigned brand) {
    CGContextSaveGState(c);
    CGContextTranslateCTM(c, 50, 45);
    for (int i = 0; i <= 28; i++) {
        BOOL major = i == 0 || i == 28 || i % 4 == 2;
        line(c, (165 + i * 7.5) * M_PI / 180, major ? 32 : 34, 36,
             major ? 1.1 : 0.7, i == 18 ? 0xf3f4f5 : major ? 0xa5a7aa : 0x636669);
    }
    CGContextSetLineCap(c, kCGLineCapRound);
    NSArray *rings = card[@"rings"];
    const unsigned colors[] = { brand, 0x799ebc, 0xd4ab6b };
    for (NSUInteger i = 0; i < MIN(3, rings.count); i++) {
        CGFloat fraction = MIN(1, MAX(0, [rings[i] doubleValue]));
        for (int pass = 0; pass < 2; pass++) {
            if (pass && fraction == 0) continue;
            CGContextSetLineWidth(c, i == 0 ? 3.5 : 1.7);
            CGContextSetStrokeColorWithColor(c, rgb(pass ? colors[i] : 0x292b2e).CGColor);
            CGContextAddArc(c, 0, 0, 28.5 - 4*i, 150*M_PI/180,
                            (150 + 240*(pass ? fraction : 1))*M_PI/180, 0);
            CGContextStrokePath(c);
        }
    }
    double burn = MIN(2, MAX(0, [card[@"burn"] doubleValue]));
    double angle = (burn < 1 ? 165 + burn*135 : 300 + (burn-1)*75)*M_PI/180;
    CGContextRotateCTM(c, angle);
    CGContextMoveToPoint(c, 0, -1.15);
    CGContextAddLineToPoint(c, 36.5, -0.22);
    CGContextAddLineToPoint(c, 36.5, 0.22);
    CGContextAddLineToPoint(c, 0, 1.15);
    CGContextClosePath(c);
    CGContextSetFillColorWithColor(c, rgb(burn > 0.05 ? 0xff654c : 0x9a9ca2).CGColor);
    CGContextSetStrokeColorWithColor(c, rgb(0x101011).CGColor);
    CGContextSetLineWidth(c, 0.5);
    CGContextDrawPath(c, kCGPathFillStroke);
    disk(c, 0, 0, 3.2, 0xbdbfc1);
    disk(c, 0, 0, 2.35, 0x17181c);
    disk(c, 0, 0, 1.2, burn > 0.05 ? 0xff654c : 0x929499);
    CGContextRestoreGState(c);
    label([NSString stringWithFormat:@"%@%%", card[@"percent"]], 50, 48, 56, 14, NSFontWeightBold, 0xf6f6f6);
    NSString *period = @{@"wk":@"주간", @"5h":@"5시간", @"mo":@"월간"}[card[@"period"]] ?: card[@"period"];
    label(period, 50, 66, 70, 9, NSFontWeightMedium, 0x98a6b9);
}

@interface LabWindow : NSWindow
@end

@implementation LabWindow
- (BOOL)canBecomeKeyWindow { return YES; }
@end

@interface LabView : NSView
@property(nonatomic, copy) NSArray<NSDictionary *> *cards;
@property(nonatomic, copy) NSDictionary<NSString *, NSImage *> *marks;
@property(nonatomic) BOOL expanded;
@property(nonatomic) NSInteger page;
@end

@implementation LabView
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (void)setExpanded:(BOOL)value {
    _expanded = value;
    self.needsDisplay = YES;
}
- (void)drawRect:(NSRect)dirtyRect {
    CGFloat width = self.expanded ? 588 : 180;
    CGFloat height = self.expanded ? 168 : 32;
    CGContextRef c = NSGraphicsContext.currentContext.CGContext;
    CGContextSaveGState(c);
    CGContextTranslateCTM(c, (NSWidth(self.bounds)-width)/2, 0);
    NSBezierPath *shell = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0, -16, width, height+16)
                                                         xRadius:16 yRadius:16];
    [rgb(0x030405) setFill];
    [shell fill];
    [rgb(0x35383c) setStroke];
    [shell stroke];
    NSUInteger active = 0;
    for (NSDictionary *card in self.cards) if ([card[@"burn"] doubleValue] > 0.05) active++;
    if (!self.expanded) {
        disk(c, 18, 16, 3, 0xff765b);
        label([NSString stringWithFormat:@"사용 중 %lu  /  %lu개", (unsigned long)active,
               (unsigned long)self.cards.count], 96, 9, 140, 11, NSFontWeightSemibold, 0xdce0e5);
    } else {
        label(@"Dash Island", 50, 10, 90, 11, NSFontWeightSemibold, 0xf6f6f7);
        label(@"예시 데이터", 123, 11, 62, 10, NSFontWeightMedium, 0xeeb581);
        label([NSString stringWithFormat:@"%ld  /  %ld", self.page+1, (long)(self.cards.count+4)/5],
              520, 10, 56, 11, NSFontWeightMedium, 0xb2bac6);
        label(@"‹", 479, 4, 20, 18, NSFontWeightMedium, self.page ? 0xffffff : 0x44474a);
        label(@"›", 560, 4, 20, 18, NSFontWeightMedium, self.page < 3 ? 0xffffff : 0x44474a);
        for (NSInteger i = 0; i < 5; i++) {
            NSDictionary *card = self.cards[self.page*5+i];
            NSString *vendor = card[@"vendor"];
            NSImage *logo = self.marks[vendor];
            unsigned color = [(@{@"claude":@0xe39a78,@"codex":@0x64c3a7,@"grok":@0xb0a8cb,@"agy":@0x82b1ed}[vendor] ?: @0x9babbc) unsignedIntValue];
            BOOL lit = [card[@"burn"] doubleValue] > 0.05;
            CGContextSaveGState(c);
            CGContextTranslateCTM(c, 20+i*112, 35);
            NSBezierPath *cardPath = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0,0,100,120)
                                                                    xRadius:15 yRadius:15];
            [rgb(lit ? 0x191313 : 0x101113) setFill];
            [cardPath fill];
            [rgb(lit ? 0x63362d : 0x292a2d) setStroke];
            [cardPath stroke];
            if (lit) {
                [rgb(0xff7458) setFill];
                [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(40,0,20,2) xRadius:1 yRadius:1] fill];
                for (int j = 0; j < 5; j++) {
                    CGFloat h = 10 - 3*abs(j-2);
                    NSRectFill(NSMakeRect(81+j*2.25, 73-h/2, 1.15, h));
                }
            }
            if (logo) [logo drawInRect:NSMakeRect(9,8,11,11) fromRect:NSZeroRect
                             operation:NSCompositingOperationSourceOver fraction:0.84 respectFlipped:YES hints:nil];
            disk(c, 89, 12, 2.7, [card[@"warn"] boolValue] ? 0xf6c657 : 0x48d196);
            dial(c, card, color);
            label(card[@"title"], 50, 86, 93, 11, NSFontWeightSemibold, 0xf0f1f2);
            NSArray *rings = card[@"rings"];
            NSString *second = card[@"second"];
            NSString *name = @{@"wk":@"주간", @"mo":@"월간", @"5h":@"5시간"}[second] ?: second;
            NSString *caption = rings.count > 1 && name.length ?
                [NSString stringWithFormat:@"%@ %.0f%%", name, [rings[1] doubleValue]*100] : @"사용량";
            label(caption, 50, 102, 90, 10, NSFontWeightMedium, 0x9daabc);
            CGContextRestoreGState(c);
        }
    }
    CGContextRestoreGState(c);
}
- (void)step:(NSInteger)delta {
    self.page = MAX(0, MIN(3, self.page + delta));
    self.needsDisplay = YES;
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    if (self.expanded && p.y < 32 && p.x > 460) {
        [self step:p.x < 515 ? -1 : 1];
    } else {
        self.expanded = !self.expanded;
        [self.window setContentSize:self.expanded ? NSMakeSize(588,168) : NSMakeSize(180,32)];
        [self.window center];
    }
}
- (void)keyDown:(NSEvent *)event {
    if (event.keyCode == 53 || ((event.modifierFlags & NSEventModifierFlagCommand) &&
        [@[@"w",@"q"] containsObject:event.charactersIgnoringModifiers])) [NSApp terminate:nil];
    else if (event.keyCode == 123 || event.keyCode == 124) [self step:event.keyCode == 123 ? -1 : 1];
    else [super keyDown:event];
}
@end

static void sample(int cycle, const char *phase) {
    struct rusage_info_v6 r = {0};
    if (proc_pid_rusage(getpid(), RUSAGE_INFO_V6, (rusage_info_t *)&r)) exit(1);
    printf("appkit,%d,%s,%.6f,%.6f\n", cycle, phase,
           r.ri_phys_footprint/1048576., r.ri_lifetime_max_phys_footprint/1048576.);
    fflush(stdout);
}

static void after(double delay, dispatch_block_t block) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay*NSEC_PER_SEC)), dispatch_get_main_queue(), block);
}

static void cycle(LabView *view, int i, int count) {
    view.expanded = YES;
    after(0.34, ^{
        [view.window displayIfNeeded];
        sample(i, "open");
        view.expanded = NO;
        after(0.34, ^{
            sample(i, "closed");
            if (i < count) cycle(view, i+1, count);
            else after(3, ^{
                sample(i, "settled");
                if ([NSProcessInfo.processInfo.environment[@"ISLAND_LAB_IDLE"] isEqual:@"1"])
                    after(33, ^{ exit(0); });
                else exit(0);
            });
        });
    });
}

static BOOL snapshot(LabView *view) {
    NSBitmapImageRep *image = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:1176
        pixelsHigh:336 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    image.size = NSMakeSize(588,168);
    [view cacheDisplayInRect:view.bounds toBitmapImageRep:image];
    NSData *png = [image representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    return [png writeToFile:@"appkit.png" atomically:YES];
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc != 2) return 2;
        BOOL empty = !strcmp(argv[1],"--empty");
        BOOL interactive = !strcmp(argv[1],"--demo");
        BOOL capture = !strcmp(argv[1],"--snapshot");
        int count = atoi(argv[1]);
        if (!empty && !interactive && !capture && (count < 1 || count > 9999)) return 2;
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        NSData *data = [NSData dataWithContentsOfFile:@"fixture.json"];
        if (!data) return 3;
        NSDictionary *fixture = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([fixture[@"cards"] count] != 20) return 3;
        NSSize size = interactive || capture ? NSMakeSize(588,168) :
            NSMakeSize([fixture[@"width"] doubleValue], [fixture[@"height"] doubleValue]);
        NSWindow *window = [[LabWindow alloc] initWithContentRect:NSMakeRect(15,10,size.width,size.height)
            styleMask:NSWindowStyleMaskBorderless|NSWindowStyleMaskFullSizeContentView
            backing:NSBackingStoreBuffered defer:NO];
        window.opaque = NO;
        window.hasShadow = NO;
        window.backgroundColor = NSColor.clearColor;
        window.releasedWhenClosed = NO;
        // Control for the runtime and a same-sized blank window. No text, assets or gauges.
        if (empty) {
            window.alphaValue = 0.015;
            window.ignoresMouseEvents = YES;
            [window orderBack:nil];
            after(0.35, ^{ sample(0, "empty"); });
            after(3.35, ^{ sample(0, "settled"); exit(0); });
            [NSApp run];
            return 0;
        }
        LabView *view = [[LabView alloc] initWithFrame:window.contentView.bounds];
        view.cards = fixture[@"cards"];
        NSMutableDictionary *marks = [NSMutableDictionary new];
        for (NSString *vendor in @[@"codex",@"claude",@"grok",@"agy"]) {
            NSString *name = [vendor isEqual:@"codex"] ? @"openai" : vendor;
            marks[vendor] = [[NSImage alloc] initWithContentsOfFile:
                            [NSString stringWithFormat:@"VendorLogos/%@.png",name]];
        }
        view.marks = marks;
        window.contentView = view;
        view.expanded = interactive || capture;
        if (interactive) {
            [window center];
            window.movableByWindowBackground = YES;
            [window makeKeyAndOrderFront:nil];
            [window makeFirstResponder:view];
            [NSApp activateIgnoringOtherApps:YES];
        } else {
            window.alphaValue = 0.015;
            window.ignoresMouseEvents = YES;
            [window orderBack:nil];
            after(0.35, ^{
                if (capture) exit(snapshot(view) ? 0 : 4);
                sample(0, "start");
                cycle(view, 1, count);
            });
        }
        [NSApp run];
    }
    return 0;
}
