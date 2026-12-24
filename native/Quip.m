#import "Library.h"
#import "MemeStack.h"
#import "quip.h"
#import <Carbon/Carbon.h>
#import <ServiceManagement/ServiceManagement.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSUserDefaults *prefs;
static NSColor *accent, *muted;
static NSImage *symbol(NSString *name) {
    return [NSImage imageWithSystemSymbolName:name accessibilityDescription:nil];
}
@interface MemeTile : NSButton
@property NSButton *bookmark;
@property NSButton *sourceLink;
@property BOOL requested;
@end
@implementation MemeTile
- (void)mouseEntered:(NSEvent *)event {
    self.bookmark.hidden = NO;
}
- (void)mouseExited:(NSEvent *)event {
    self.bookmark.hidden = self.bookmark.enabled;
}
@end
static NSTextField *label(NSView *view, NSRect frame, NSString *text, CGFloat size, NSColor *color) {
    NSTextField *field = [NSTextField labelWithString:text];
    field.frame = frame;
    field.font = [NSFont systemFontOfSize:size weight:NSFontWeightMedium];
    field.textColor = color;
    field.lineBreakMode = NSLineBreakByTruncatingTail;
    [view addSubview:field];
    return field;
}
static NSButton *button(NSView *view, NSRect frame, NSString *title, NSString *icon, SEL action) {
    NSButton *b = [NSButton buttonWithTitle:title target:NSApp.delegate action:action];
    b.frame = frame;
    b.bordered = NO;
    b.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    b.contentTintColor = muted;
    b.focusRingType = NSFocusRingTypeNone;
    if (icon) {
        b.image = symbol(icon);
        b.imagePosition = title.length ? NSImageLeft : NSImageOnly;
        if (title.length)
            b.imageHugsTitle = YES;
    }
    [view addSubview:b];
    return b;
}
static void line(NSView *view, CGFloat y) {
    NSBox *rule = [[NSBox alloc] initWithFrame:NSMakeRect(0, y, view.frame.size.width, 1)];
    rule.boxType = NSBoxSeparator;
    [view addSubview:rule];
}
@interface Surface : NSView
@property(copy) void (^drop)(NSArray *);
@end
@implementation Surface
- (void)drawRect:(NSRect)dirtyRect {
    [[NSColor colorWithSRGBRed:.105 green:.106 blue:.122 alpha:1] setFill];
    NSRectFill(dirtyRect);
}
- (BOOL)isFlipped {
    return YES;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)sender {
    return NSDragOperationCopy;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)sender {
    NSArray *urls =
        [sender.draggingPasteboard readObjectsForClasses:@[ NSURL.class ]
                                                 options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}];
    if (urls.count && self.drop) {
        self.drop(urls);
        return YES;
    }
    return NO;
}
@end
@interface PickerPanel : NSPanel
@end
@implementation PickerPanel
- (BOOL)canBecomeKeyWindow {
    return YES;
}
@end

@interface Quip : NSObject <NSApplicationDelegate, NSWindowDelegate, NSTextFieldDelegate> {
    NSStatusItem *status;
    PickerPanel *panel;
    Surface *pickerView, *grid, *settings;
    NSScrollView *scroll;
    NSTextField *search, *footer, *notice, *shortcutNotice;
    NSSecureTextField *keyField;
    NSButton *recorder;
    NSMutableArray<NSButton *> *tabs;
    NSMutableArray<MemeTile *> *tiles;
    Library *library;
    MemeStack *cloud;
    NSArray *results, *onlineResults;
    NSString *onlineMessage;
    NSUInteger selected, tab, localCount;
    BOOL recording, modal, onboarding, searching, showingImports;
    EventHotKeyRef hotkey;
    NSTimer *debounce;
}
- (void)toggle:(id)sender;
@end

static OSStatus pressed(EventHandlerCallRef next, EventRef event, void *app) {
    [(__bridge Quip *)app toggle:nil];
    return noErr;
}

@implementation Quip
- (void)applicationDidFinishLaunching:(NSNotification *)n {
    prefs = NSUserDefaults.standardUserDefaults;
    [prefs registerDefaults:@{
        @"menu" : @YES,
        @"code" : @(kVK_Space),
        @"mods" : @(controlKey | optionKey),
        @"shortcut" : @"⌃ ⌥ Space"
    }];
    accent = [NSColor colorWithSRGBRed:1 green:.72 blue:.39 alpha:1];
    muted = [NSColor colorWithWhite:.72 alpha:1];
    NSApp.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    cloud = [MemeStack new];
    library = [Library new];
    __weak Quip *weak = self;
    cloud.expired = ^{
        [weak clearOnlineResults];
    };
    library.changed = ^(NSString *message) {
        [weak libraryUpdated:message];
    };
    EventTypeSpec event = {kEventClassKeyboard, kEventHotKeyPressed};
    InstallApplicationEventHandler(pressed, 1, &event, (__bridge void *)self, NULL);
    [self bind:[prefs integerForKey:@"code"] mods:[prefs integerForKey:@"mods"]];
    status = [NSStatusBar.systemStatusBar statusItemWithLength:NSSquareStatusItemLength];
    status.button.image = symbol(@"face.smiling.inverse");
    status.button.toolTip = @"Quip";
    status.button.target = self;
    status.button.action = @selector(toggle:);
    [status.button sendActionOn:NSEventMaskLeftMouseUp | NSEventMaskRightMouseUp];
    [self visibility];
    panel = [[PickerPanel alloc]
        initWithContentRect:NSMakeRect(0, 0, 560, 436)
                  styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                    backing:NSBackingStoreBuffered
                      defer:NO];
    panel.title = @"Quip";
    panel.delegate = self;
    panel.floatingPanel = YES;
    panel.collectionBehavior =
        NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    panel.opaque = NO;
    panel.backgroundColor = NSColor.clearColor;
    panel.hasShadow = YES;
    panel.hidesOnDeactivate = NO;
    panel.movableByWindowBackground = YES;
    [self buildPicker];
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown
                                          handler:^NSEvent *(NSEvent *event) {
                                              return [weak handle:event] ? nil : event;
                                          }];
    onboarding = ![prefs boolForKey:@"setup"];
    if (onboarding || !hotkey)
        [self showSettings];
    NSAppleEventDescriptor *launch = NSAppleEventManager.sharedAppleEventManager.currentAppleEvent;
    if ([launch paramDescriptorForKeyword:keyAEPropData].enumCodeValue != keyAELaunchedAsLogInItem ||
        onboarding || !hotkey)
        [self show:NO];
}
- (BOOL)bind:(UInt32)code mods:(UInt32)mods {
    EventHotKeyRef candidate = NULL;
    if (hotkey && code == [prefs integerForKey:@"code"] && mods == [prefs integerForKey:@"mods"])
        return YES;
    if (RegisterEventHotKey(code, mods, (EventHotKeyID){'Quip', 1}, GetApplicationEventTarget(), 0,
                            &candidate) != noErr)
        return NO;
    if (hotkey)
        UnregisterEventHotKey(hotkey);
    hotkey = candidate;
    return YES;
}
- (void)visibility {
    BOOL dock = [prefs boolForKey:@"dock"];
    if (!dock && !hotkey)
        [prefs setBool:YES forKey:@"menu"];
    status.visible = [prefs boolForKey:@"menu"];
    [NSApp setActivationPolicy:dock ? NSApplicationActivationPolicyRegular
                                    : NSApplicationActivationPolicyAccessory];
}
- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    [self show:NO];
    return NO;
}
- (void)show:(BOOL)fromMenu {
    [cloud checkExpiry];
    NSScreen *screen = fromMenu ? status.button.window.screen : NSScreen.mainScreen;
    NSRect bounds = screen.visibleFrame;
    CGFloat x = NSMidX(bounds) - 280, y = NSMidY(bounds) + 250;
    if (fromMenu) {
        x = NSMidX(status.button.window.frame) - 280;
        y = NSMinY(status.button.window.frame) - 6;
    }
    [panel setFrameTopLeftPoint:NSMakePoint(MAX(NSMinX(bounds) + 6, MIN(x, NSMaxX(bounds) - 566)),
                                            MIN(y, NSMaxY(bounds) - 4))];
    [panel makeKeyAndOrderFront:nil];
    if (panel.contentView == pickerView) {
        [self refresh];
        [panel makeFirstResponder:search];
        [search selectText:nil];
    }
}
- (void)toggle:(id)sender {
    if (modal)
        return;
    NSEvent *event = NSApp.currentEvent;
    if (sender &&
        (event.type == NSEventTypeRightMouseUp || (event.modifierFlags & NSEventModifierFlagControl))) {
        if (panel.isVisible)
            [self hide];
        NSMenu *menu = [NSMenu new];
        [menu addItemWithTitle:@"Settings…" action:@selector(openSettings:) keyEquivalent:@","].target = self;
        [menu addItem:NSMenuItem.separatorItem];
        [menu addItemWithTitle:@"Quit Quip" action:@selector(terminate:) keyEquivalent:@"q"].target = NSApp;
        NSRect frame = status.button.window.frame;
        [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMinX(frame), NSMinY(frame)) inView:nil];
        return;
    }
    if (panel.isVisible)
        [self hide];
    else
        [self show:sender != nil];
}
- (void)openSettings:(id)sender {
    [self showSettings];
    [self show:YES];
}
- (void)hide {
    [debounce invalidate];
    [cloud cancel];
    recording = NO;
    keyField.stringValue = @"";
    [panel orderOut:nil];
    [self clearGrid];
    showingImports = NO;
    if (onboarding)
        [self showSettings];
    if (!onboarding) {
        panel.contentView = pickerView;
        search.stringValue = @"";
        tab = 0;
    }
}
- (void)windowDidResignKey:(NSNotification *)n {
    if (!modal && panel.isVisible)
        [self hide];
}
- (Surface *)surface {
    Surface *v = [[Surface alloc] initWithFrame:NSMakeRect(0, 0, 560, 436)];
    v.wantsLayer = YES;
    v.layer.cornerRadius = 20;
    v.layer.masksToBounds = YES;
    v.layer.borderColor = [NSColor colorWithWhite:1 alpha:.19].CGColor;
    v.layer.borderWidth = 1;
    return v;
}
- (void)buildPicker {
    pickerView = [self surface];
    panel.contentView = pickerView;
    [pickerView registerForDraggedTypes:@[ NSPasteboardTypeFileURL ]];
    __weak Quip *weak = self;
    pickerView.drop = ^(NSArray *urls) {
        [weak addFiles:urls];
    };
    NSImageView *glass = [NSImageView imageViewWithImage:symbol(@"magnifyingglass")];
    glass.frame = NSMakeRect(19, 20, 22, 22);
    glass.contentTintColor = muted;
    [pickerView addSubview:glass];
    search = [[NSTextField alloc] initWithFrame:NSMakeRect(49, 17, 413, 30)];
    search.font = [NSFont systemFontOfSize:21 weight:NSFontWeightRegular];
    search.bordered = NO;
    search.drawsBackground = NO;
    search.focusRingType = NSFocusRingTypeNone;
    search.delegate = self;
    search.usesSingleLineMode = YES;
    [pickerView addSubview:search];
    button(pickerView, NSMakeRect(470, 13, 36, 36), @"", @"plus", @selector(choose)).toolTip =
        @"Import images (⌘O)";
    button(pickerView, NSMakeRect(510, 13, 36, 36), @"", @"gearshape", @selector(showSettings)).toolTip =
        @"Settings (⌘,)";
    line(pickerView, 61);
    tabs = [NSMutableArray array];
    NSArray *titles = @[ @"All", @"Favorites", @"My Library" ];
    NSArray *icons = @[ @"square.grid.2x2", @"star", @"photo.stack" ];
    for (int i = 0; i < 3; i++) {
        NSButton *b = button(pickerView, NSMakeRect(15 + i * 116, 71, 112, 29), titles[i], icons[i],
                             @selector(switchTab:));
        b.wantsLayer = YES;
        b.layer.cornerRadius = 8;
        b.tag = i;
        [tabs addObject:b];
    }
    scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(12, 110, 536, 279)];
    scroll.drawsBackground = NO;
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    grid = [[Surface alloc] initWithFrame:scroll.bounds];
    scroll.documentView = grid;
    [pickerView addSubview:scroll];
    scroll.contentView.postsBoundsChangedNotifications = YES;
    [NSNotificationCenter.defaultCenter addObserverForName:NSViewBoundsDidChangeNotification
                                                    object:scroll.contentView
                                                     queue:nil
                                                usingBlock:^(NSNotification *note) {
                                                    [weak loadVisibleImages];
                                                }];
    line(pickerView, 396);
    footer = label(pickerView, NSMakeRect(18, 407, 248, 20), @"", 12, muted);
    label(pickerView, NSMakeRect(268, 407, 276, 20), @"← ↑ ↓ →  Move     ↩  Copy     esc  Close", 12, muted)
        .alignment = NSTextAlignmentRight;
}
- (void)switchTab:(NSButton *)sender {
    showingImports = NO;
    if (tab != 0 && sender.tag == 0)
        search.stringValue = @""; // Don't send a private search when switching back to All.
    tab = sender.tag;
    [self refresh];
    [panel makeFirstResponder:search];
}
- (void)controlTextDidChange:(NSNotification *)n {
    if (n.object == search)
        [self refresh];
}
- (void)libraryUpdated:(NSString *)message {
    if (!panel.isVisible || panel.contentView != pickerView)
        return;
    [self renderMatches];
    if (message)
        footer.stringValue = message;
}
- (void)clearGrid {
    tiles = nil;
    results = nil;
    onlineResults = nil;
    onlineMessage = nil;
    grid.subviews = @[];
}
- (void)clearOnlineResults {
    [self clearGrid];
    if (panel.isVisible && panel.contentView == pickerView)
        [self refresh];
}
- (void)refresh {
    [debounce invalidate];
    [cloud cancel];
    for (NSButton *b in tabs) {
        b.contentTintColor = b.tag == tab ? accent : muted;
        b.layer.backgroundColor = b.tag == tab ? [accent colorWithAlphaComponent:.11].CGColor : nil;
    }
    BOOL online = tab == 0 && cloud.hasKey;
    search.placeholderString = online     ? @"Search your memes and MemeStack…"
                               : tab == 1 ? @"Search Favorites…"
                                          : @"Search your memes…";
    NSString *q =
        [search.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    searching = q.length > 0;
    [self clearGrid];
    selected = 0;
    [grid scrollPoint:NSZeroPoint];
    if (online)
        onlineMessage = searching ? @"Searching MemeStack…" : @"Loading trending memes…";
    [self renderMatches];
    if (!online)
        return;
    void (^fetch)(NSTimer *) = ^(NSTimer *timer) {
        [self->cloud search:q
                 completion:^(NSArray *items, NSString *error) {
                     self->onlineResults = items;
                     self->onlineMessage = error;
                     [self renderMatches];
                 }];
    };
    if (q.length)
        debounce = [NSTimer scheduledTimerWithTimeInterval:.3 repeats:NO block:fetch];
    else
        fetch(nil);
}
- (void)renderMatches {
    NSString *q =
        [search.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSArray *local =
        showingImports && tab == 2 && !q.length ? library.items.copy : [library matches:q favorites:tab == 1];
    localCount = local.count;
    NSMutableArray *items = local.mutableCopy;
    for (NSDictionary *card in onlineResults) {
        NSDictionary *saved = [library bookmark:card[@"id"]];
        if (saved)
            [cloud remember:card];
        if (!saved || ![local containsObject:saved])
            [items addObject:card];
    }
    NSUInteger previous = selected < results.count ? [items indexOfObjectIdenticalTo:results[selected]] : NSNotFound;
    selected = previous == NSNotFound ? 0 : previous;
    NSString *message = onlineMessage;
    results = items;
    grid.subviews = @[];
    tiles = [NSMutableArray array];
    NSUInteger remoteCount = items.count - localCount;
    CGFloat localHeight = ceil(localCount / 4.0) * 136;
    CGFloat remoteHeight = 100, remoteStride = remoteHeight + 24;
    CGFloat contentHeight =
        MAX(279, localHeight + (remoteCount ? 26 + ceil(remoteCount / 4.0) * remoteStride : 0));
    scroll.hasVerticalScroller = contentHeight > 279;
    [grid setFrameSize:NSMakeSize(scroll.contentSize.width, contentHeight)];
    footer.stringValue =
        [NSString stringWithFormat:@"%lu %@", items.count, items.count == 1 ? @"meme" : @"memes"];
    if (remoteCount) {
        label(grid, NSMakeRect(5, localHeight + 3, 320, 20),
              searching ? @"From MemeStack" : @"Trending on MemeStack", 12, muted);
        footer.stringValue =
            [NSString stringWithFormat:@"%lu in library  ·  %lu on MemeStack", localCount, remoteCount];
    } else if (items.count && message)
        footer.stringValue = message;
    if (tab == 2 && library.importing) {
        footer.stringValue = [NSString stringWithFormat:@"Importing %lu remaining…", library.importing];
        if (!items.count) {
            NSProgressIndicator *spinner =
                [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(252, 88, 32, 32)];
            spinner.style = NSProgressIndicatorStyleSpinning;
            [grid addSubview:spinner];
            [spinner startAnimation:nil];
            label(grid, NSMakeRect(8, 135, 520, 26), @"Adding to My Library…", 17, NSColor.whiteColor)
                .alignment = NSTextAlignmentCenter;
            return;
        }
    }
    if (!items.count) {
        BOOL onlineNotice = message != nil;
        BOOL start = !message && !searching && tab != 1;
        if (!message)
            message = searching ? @"No matching memes"
                      : start   ? @"Your library is empty"
                                : @"No favorites yet";
        BOOL connect = [message hasPrefix:@"Check your MemeStack"];
        BOOL loading = [message hasSuffix:@"…"];
        NSImageView *art = [NSImageView imageViewWithImage:symbol(start      ? @"photo.stack"
                                                                  : tab == 1 ? @"star"
                                                                  : loading  ? @"globe"
                                                                             : @"text.magnifyingglass")];
        art.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:40
                                                                                  weight:NSFontWeightMedium];
        art.frame = NSMakeRect(230, 48, 76, 60);
        art.contentTintColor = accent;
        [grid addSubview:art];
        label(grid, NSMakeRect(8, 119, 520, 26), message, 18, NSColor.whiteColor).alignment =
            NSTextAlignmentCenter;
        NSString *hint = start                    ? @"Drop still images here or import them from your Mac."
                         : loading                ? @""
                         : connect                ? @"Update your API key to search online."
                         : onlineNotice           ? @"You can still search My Library and Favorites offline."
                         : tab == 1 && !searching ? @"Right-click a meme in your library to favorite it."
                         : tab == 2               ? @"Search by situation, feeling or caption."
                                                  : @"Try another phrase or import more images.";
        label(grid, NSMakeRect(8, 149, 520, 22), hint, 13, muted).alignment = NSTextAlignmentCenter;
        if (start || connect) {
            BOOL offerKey = start && !tab && !cloud.hasKey;
            if (offerKey)
                button(grid, NSMakeRect(269, 188, 164, 34), @"Connect MemeStack", nil,
                       @selector(showSettings))
                    .contentTintColor = accent;
            NSButton *b = button(grid, NSMakeRect(offerKey ? 107 : 193, 188, 150, 34),
                                 start ? @"Import images" : @"Open Settings", nil,
                                 start ? @selector(choose) : @selector(showSettings));
            b.wantsLayer = YES;
            b.layer.backgroundColor = accent.CGColor;
            b.layer.cornerRadius = 9;
            b.contentTintColor = NSColor.blackColor;
        }
    }
    for (NSUInteger i = 0; i < items.count; i++) {
        CGFloat stride = floor(grid.frame.size.width / 4);
        NSDictionary *item = items[i];
        NSUInteger position = i < localCount ? i : i - localCount;
        CGFloat x = 3 + position % 4 * stride,
                y = 2 +
                    (i < localCount ? position / 4 * 136 : localHeight + 26 + position / 4 * remoteStride);
        MemeTile *tile = [[MemeTile alloc]
            initWithFrame:NSMakeRect(x, y, stride - 6, i < localCount ? 128 : remoteHeight)];
        tile.bordered = NO;
        tile.title = @"";
        tile.target = self;
        tile.action = @selector(pick:);
        tile.focusRingType = NSFocusRingTypeNone;
        [grid addSubview:tile];
        tile.tag = i;
        tile.wantsLayer = YES;
        tile.layer.cornerRadius = 11;
        tile.layer.masksToBounds = YES;
        tile.layer.backgroundColor = [NSColor colorWithWhite:.18 alpha:1].CGColor;
        tile.imagePosition = NSImageOnly;
        tile.imageScaling = NSImageScaleProportionallyUpOrDown;
        tile.toolTip = item[@"title"];
        [tile setAccessibilityLabel:item[@"title"]];
        [tiles addObject:tile];
        if (item[@"page"] || item[@"postID"]) {
            tile.image = nil;
            NSButton *link =
                button(grid, NSMakeRect(x, NSMaxY(tile.frame) - (item[@"postID"] ? 21 : 0), stride - 6, 19),
                       @"via MemeStack", nil, @selector(attribution:));
            link.tag = i;
            tile.sourceLink = link;
            if (item[@"postID"]) {
                link.font = [NSFont systemFontOfSize:11];
                link.image = symbol(@"globe");
                link.imagePosition = NSImageLeft;
                link.imageHugsTitle = YES;
                link.wantsLayer = YES;
                link.layer.backgroundColor = [NSColor colorWithWhite:.1 alpha:.93].CGColor;
                link.contentTintColor = NSColor.whiteColor;
            } else {
                link.font = [NSFont systemFontOfSize:10];
                link.contentTintColor = [NSColor colorWithWhite:.6 alpha:1];
            }
        }
        if (item[@"page"]) {
            [self configureBookmark:tile];
        } else {
            NSMenu *menu = [NSMenu new];
            BOOL star = [item[@"star"] boolValue];
            for (NSString *title in @[
                     star ? @"Remove from Favorites" : @"Add to Favorites",
                     item[@"postID"] ? @"Rename and Edit Tags…" : @"Rename…", @"Remove from Library…"
                 ]) {
                NSMenuItem *option = [menu addItemWithTitle:title action:@selector(edit:) keyEquivalent:@""];
                option.target = self;
                option.representedObject = item;
            }
            tile.menu = menu;
            if (!item[@"words"]) {
                NSProgressIndicator *spinner =
                    [[NSProgressIndicator alloc] initWithFrame:NSMakeRect(7, 101, 19, 19)];
                spinner.style = NSProgressIndicatorStyleSpinning;
                spinner.toolTip = @"Indexing for search. You can copy this image now.";
                [tile addSubview:spinner];
                [spinner startAnimation:nil];
                if (tab == 2 && !library.importing)
                    footer.stringValue = @"Ready to copy · Indexing for search…";
            }
            if (star) {
                NSImageView *badge = [NSImageView imageViewWithImage:symbol(@"star.circle.fill")];
                badge.frame = NSMakeRect(NSWidth(tile.bounds) - 27, 5, 22, 22);
                badge.contentTintColor = accent;
                [tile addSubview:badge];
            }
        }
    }
    [self highlight:NO];
    [self loadVisibleImages];
}
- (void)configureBookmark:(MemeTile *)tile {
    BOOL saved = [library bookmark:results[tile.tag][@"id"]] != nil;
    if (!tile.bookmark) {
        tile.bookmark =
            button(tile, NSMakeRect(NSWidth(tile.bounds) - 34, NSHeight(tile.bounds) - 34, 28, 28), @"",
                   @"bookmark", @selector(saveBookmark:));
        tile.bookmark.tag = tile.tag;
        tile.bookmark.wantsLayer = YES;
        tile.bookmark.layer.cornerRadius = 8;
        tile.bookmark.layer.backgroundColor = [NSColor colorWithWhite:.08 alpha:.88].CGColor;
        [tile addTrackingArea:[[NSTrackingArea alloc]
                                  initWithRect:NSZeroRect
                                       options:NSTrackingActiveAlways | NSTrackingMouseEnteredAndExited |
                                               NSTrackingInVisibleRect
                                         owner:tile
                                      userInfo:nil]];
    }
    NSString *title = saved ? @"Saved in My Library" : @"Save to My Library";
    tile.bookmark.toolTip = title;
    [tile.bookmark setAccessibilityLabel:title];
    tile.bookmark.image = symbol(saved ? @"bookmark.fill" : @"bookmark");
    tile.bookmark.contentTintColor = saved ? accent : NSColor.whiteColor;
    tile.bookmark.enabled = !saved;
    tile.bookmark.hidden = !saved;
    tile.menu = [NSMenu new];
    tile.menu.autoenablesItems = NO;
    NSMenuItem *option = [tile.menu addItemWithTitle:title action:@selector(saveBookmark:) keyEquivalent:@""];
    option.tag = tile.tag;
    option.target = self;
    option.enabled = !saved;
}
- (void)saveBookmark:(id)sender {
    MemeTile *tile = tiles[[sender tag]];
    NSDictionary *card = results[tile.tag];
    NSString *title =
        [search.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([library addBookmark:card[@"id"] title:title]) {
        [cloud remember:card];
        [self configureBookmark:tile];
        footer.stringValue = @"Saved to My Library";
    }
}
- (void)editBookmark:(NSMutableDictionary *)item {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Edit bookmark";
    alert.informativeText =
        @"Quip saves a link and loads the image from MemeStack. The bookmark name and tags stay on this Mac.";
    NSView *fields = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 290, 62)];
    NSTextField *name = [NSTextField textFieldWithString:item[@"title"]];
    name.placeholderString = @"Bookmark name";
    name.frame = NSMakeRect(0, 34, 290, 26);
    NSTextField *tags = [NSTextField textFieldWithString:item[@"words"] ?: @""];
    tags.placeholderString = @"Tags (optional)";
    tags.frame = NSMakeRect(0, 0, 290, 26);
    [fields addSubview:name];
    [fields addSubview:tags];
    alert.accessoryView = fields;
    alert.window.initialFirstResponder = name;
    [alert addButtonWithTitle:@"Save"];
    [alert addButtonWithTitle:@"Cancel"];
    modal = YES;
    [NSApp activate];
    BOOL accepted = [alert runModal] == NSAlertFirstButtonReturn;
    modal = NO;
    [panel makeKeyAndOrderFront:nil];
    if (!accepted)
        return;
    NSString *title =
        [name.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (title.length)
        item[@"title"] = title;
    item[@"words"] = tags.stringValue;
    [library save];
}
- (void)loadVisibleImages {
    NSRect visible = NSInsetRect(scroll.contentView.bounds, 0, -136);
    NSMutableArray *missing = [NSMutableArray array];
    for (MemeTile *tile in tiles) {
        NSDictionary *item = results[tile.tag];
        if (tile.sourceLink) {
            if (tile.image || !NSIntersectsRect(scroll.contentView.bounds, tile.frame))
                continue;
            NSDictionary *card = item[@"postID"] ? [cloud card:item[@"postID"]] : item;
            tile.sourceLink.enabled = card != nil;
            if (!card) {
                tile.imagePosition = NSNoImage;
                tile.title = item[@"title"];
                tile.lineBreakMode = NSLineBreakByTruncatingTail;
                if (!tile.requested) {
                    tile.requested = YES;
                    [missing addObject:item[@"postID"]];
                }
                continue;
            }
            tile.title = @"";
            tile.imagePosition = NSImageOnly;
            tile.image = symbol(@"photo");
            if (![card[@"thumb"] length] || [card[@"credit"] length]) {
                tile.imagePosition = NSNoImage;
                tile.title = [NSString
                    stringWithFormat:@"%@ ↗", [card[@"credit"] length] ? card[@"credit"] : item[@"title"]];
                tile.font = [NSFont systemFontOfSize:11];
                tile.lineBreakMode = NSLineBreakByWordWrapping;
                tile.toolTip = [tile.title stringByAppendingString:@" · Open on MemeStack"];
            } else {
                [cloud thumbnail:card[@"thumb"]
                      completion:^(NSImage *image) {
                          tile.image = image ?: symbol(@"exclamationmark.triangle");
                      }];
            }
            continue;
        }
        if (NSIntersectsRect(visible, tile.frame)) {
            tile.image = [library thumbnail:results[tile.tag]];
        } else
            tile.image = nil;
    }
    if (missing.count && cloud.hasKey) {
        [cloud resolve:missing
            completion:^(NSString *error) {
                [self loadVisibleImages];
                [self preloadSelection];
                if (error && self->tiles.count)
                    self->footer.stringValue = error;
            }];
    }
}
- (void)preloadSelection {
    NSDictionary *item = tiles.count ? results[selected] : nil;
    NSDictionary *card = item[@"postID"] ? [cloud card:item[@"postID"]] : item;
    [cloud preload:[card[@"credit"] length] ? nil : card[@"full"]];
}
- (void)highlight:(BOOL)reveal {
    [self preloadSelection];
    for (NSButton *tile in tiles) {
        tile.layer.borderColor = accent.CGColor;
        tile.layer.borderWidth = tile.tag == selected ? 3 : 0;
        if (reveal && tile.tag == selected) {
            NSRect frame = tile.frame;
            if (selected >= localCount)
                frame.size.height += 19;
            [grid scrollRectToVisible:frame];
        }
    }
}
- (void)attribution:(NSButton *)b {
    NSDictionary *item = results[b.tag];
    NSDictionary *card = item[@"postID"] ? [cloud card:item[@"postID"]] : item;
    if (card[@"page"])
        [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:card[@"page"]]];
}
- (void)pick:(NSButton *)b {
    NSMutableDictionary *item = results[b.tag];
    if (item[@"page"] || item[@"postID"]) {
        NSDictionary *card = item[@"postID"] ? [cloud card:item[@"postID"]] : item;
        if (!card) {
            footer.stringValue = cloud.hasKey ? @"Bookmark unavailable. Try again later."
                                              : @"Add a MemeStack key in Settings.";
            return;
        }
        if (![card[@"full"] length] || [card[@"credit"] length]) {
            [self attribution:b];
            return;
        }
        footer.stringValue = @"Copying…";
        [cloud fullImage:card[@"full"]
              completion:^(NSImage *image) {
                  [self copyImage:image local:[self->library bookmark:card[@"id"]]];
              }];
    } else
        [self copyImage:[[NSImage alloc] initWithContentsOfURL:[library file:item]] local:item];
}
- (void)copyImage:(NSImage *)image local:(NSMutableDictionary *)item {
    if (!image) {
        footer.stringValue = @"Couldn’t load image";
        return;
    }
    NSData *png = [[NSBitmapImageRep imageRepWithData:image.TIFFRepresentation]
        representationUsingType:NSBitmapImageFileTypePNG
                     properties:@{}];
    if (!png) {
        footer.stringValue = @"Couldn’t load image";
        return;
    }
    NSPasteboard *pb = NSPasteboard.generalPasteboard;
    [pb clearContents];
    if (![pb setData:png forType:NSPasteboardTypePNG]) {
        footer.stringValue = @"Couldn’t copy image";
        return;
    }
    if (item) {
        item[@"uses"] = @([item[@"uses"] integerValue] + 1);
        [library save];
    }
    [self hide];
}
- (void)addFiles:(NSArray *)files {
    tab = 2;
    showingImports = YES;
    search.stringValue = @"";
    [library importFiles:files];
    [self refresh];
}
- (void)choose {
    NSOpenPanel *dialog = NSOpenPanel.openPanel;
    dialog.allowedContentTypes = @[ UTTypePNG, UTTypeJPEG, UTTypeWebP, UTTypeHEIC, UTTypeTIFF ];
    dialog.allowsMultipleSelection = YES;
    modal = YES;
    [NSApp activate];
    if ([dialog runModal] == NSModalResponseOK)
        [self addFiles:dialog.URLs];
    modal = NO;
    [panel makeKeyAndOrderFront:nil];
    [panel makeFirstResponder:search];
}
- (void)edit:(NSMenuItem *)action {
    NSMutableDictionary *item = action.representedObject;
    if (item[@"postID"] && [action.title hasPrefix:@"Rename"]) {
        [self editBookmark:item];
    } else if ([action.title hasSuffix:@"Favorites"]) {
        item[@"star"] = @(![item[@"star"] boolValue]);
        [library save];
    } else {
        BOOL rename = [action.title hasPrefix:@"Rename"];
        NSAlert *alert = [NSAlert new];
        alert.messageText = rename ? @"Rename meme" : @"Remove this meme?";
        NSTextField *field = [NSTextField textFieldWithString:item[@"title"]];
        field.frame = NSMakeRect(0, 0, 270, 24);
        if (rename) {
            alert.accessoryView = field;
            alert.window.initialFirstResponder = field;
        } else
            alert.informativeText = item[@"postID"] ? @"Only the bookmark and your tags will be removed."
                                                    : @"The original file will stay on your Mac.";
        [alert addButtonWithTitle:rename ? @"Save" : @"Remove"];
        [alert addButtonWithTitle:@"Cancel"];
        modal = YES;
        [NSApp activate];
        if ([alert runModal] == NSAlertFirstButtonReturn) {
            if (!rename)
                [library remove:item];
            else if (field.stringValue.length) {
                item[@"title"] = field.stringValue;
                [library save];
            }
        }
        modal = NO;
        [panel makeKeyAndOrderFront:nil];
    }
    [self refresh];
}

- (void)showSettings {
    [debounce invalidate];
    [cloud cancel];
    [self clearGrid];
    recording = NO;
    settings = [self surface];
    panel.contentView = settings;
    label(settings, NSMakeRect(23, 19, 340, 30), onboarding ? @"Welcome to Quip" : @"Settings", 22,
          NSColor.whiteColor);
    NSButton *done = button(settings, NSMakeRect(424, 16, 114, 33), onboarding ? @"Get started" : @"Done",
                            nil, @selector(done));
    done.wantsLayer = YES;
    done.layer.cornerRadius = 9;
    done.layer.backgroundColor = accent.CGColor;
    done.contentTintColor = NSColor.blackColor;
    line(settings, 63);
    label(settings, NSMakeRect(23, 75, 280, 21), @"Open Quip from anywhere", 14, NSColor.whiteColor);
    shortcutNotice = label(settings, NSMakeRect(23, 96, 345, 20),
                           hotkey ? @"" : @"Shortcut unavailable. Choose another.", 12, accent);
    recorder = button(settings, NSMakeRect(370, 75, 165, 32), [prefs stringForKey:@"shortcut"], @"keyboard",
                      @selector(record));
    recorder.wantsLayer = YES;
    recorder.layer.cornerRadius = 8;
    recorder.layer.backgroundColor = [NSColor colorWithWhite:1 alpha:.09].CGColor;
    recorder.contentTintColor = accent;
    NSArray *titles = @[ @"Show in menu bar", @"Show in Dock and ⌘ Tab", @"Launch at login" ];
    for (int i = 0; i < 3; i++) {
        label(settings, NSMakeRect(23, 124 + i * 38, 320, 23), titles[i], 14, NSColor.whiteColor);
        NSSwitch *toggle = [[NSSwitch alloc] initWithFrame:NSMakeRect(490, 120 + i * 38, 46, 26)];
        toggle.tag = i;
        toggle.target = self;
        toggle.action = @selector(change:);
        toggle.state = i == 2 ? SMAppService.mainAppService.status == SMAppServiceStatusEnabled
                              : [prefs boolForKey:i ? @"dock" : @"menu"];
        [toggle setAccessibilityLabel:titles[i]];
        [settings addSubview:toggle];
    }
    line(settings, 237);
    label(settings, NSMakeRect(23, 253, 300, 23), @"MemeStack API key", 15, NSColor.whiteColor);
    button(settings, NSMakeRect(401, 248, 137, 29), @"Get a free key ↗", nil, @selector(getKey))
        .contentTintColor = accent;
    label(settings, NSMakeRect(23, 279, 510, 21),
          @"Only All sends searches to MemeStack. Bookmark previews use online IDs.", 13, muted);
    keyField = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(24, 310, 340, 29)];
    keyField.placeholderString =
        cloud.hasKey ? @"Saved in Keychain · Enter a replacement" : @"Paste your API key";
    keyField.bezelStyle = NSTextFieldRoundedBezel;
    [settings addSubview:keyField];
    button(settings, NSMakeRect(372, 308, 75, 30), @"Save", nil, @selector(storeKey)).contentTintColor =
        accent;
    button(settings, NSMakeRect(452, 308, 85, 30), @"Remove", nil, @selector(removeKey)).enabled =
        cloud.hasKey;
    notice = label(settings, NSMakeRect(23, 352, 513, 22), @"", 13, accent);
    line(settings, 385);
    button(settings, NSMakeRect(12, 393, 99, 32), @"Quit Quip", nil, @selector(quit));
    label(settings, NSMakeRect(395, 402, 140, 20), @"Quip   0.1.0", 12, muted).alignment =
        NSTextAlignmentRight;
    [panel makeFirstResponder:nil];
}
- (void)quit {
    [NSApp terminate:nil];
}
- (void)getKey {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"https://memestack.ai/developers/keys"]];
}
- (void)storeKey {
    NSString *key = [keyField.stringValue
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!key.length ||
        [key rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) {
        notice.stringValue = @"Enter a valid API key.";
        return;
    }
    if ([cloud saveKey:key]) {
        search.stringValue = @"";
        tab = 0;
        [self showSettings];
        notice.stringValue = @"Saved in macOS Keychain.";
    } else
        notice.stringValue = @"Keychain denied access. Your key wasn’t saved.";
}
- (void)removeKey {
    if ([cloud saveKey:@""]) {
        [self showSettings];
        notice.stringValue = @"Key removed.";
    } else
        notice.stringValue = @"Couldn’t remove key from Keychain.";
}
- (void)change:(NSSwitch *)toggle {
    notice.stringValue = @"";
    if (toggle.tag == 2) {
        NSError *error = nil;
        SMAppService *app = SMAppService.mainAppService;
        if (toggle.state)
            [app registerAndReturnError:&error];
        else
            [app unregisterAndReturnError:&error];
        toggle.state = app.status == SMAppServiceStatusEnabled;
        if (error)
            notice.stringValue = error.localizedDescription;
        if (app.status == SMAppServiceStatusRequiresApproval)
            notice.stringValue = @"Allow Quip in System Settings → Login Items.";
        return;
    }
    NSString *key = toggle.tag ? @"dock" : @"menu";
    if (!toggle.state && !hotkey && ![prefs boolForKey:toggle.tag ? @"menu" : @"dock"]) {
        toggle.state = YES;
        shortcutNotice.stringValue = @"Set a working shortcut before hiding both icons.";
        return;
    }
    [prefs setBool:toggle.state forKey:key];
    [self visibility];
}
- (void)record {
    recording = YES;
    recorder.title = @"Press shortcut";
    shortcutNotice.stringValue = @"Include Control, Option or Command. Esc cancels.";
}
- (void)done {
    if (keyField.stringValue.length) {
        [self storeKey];
        if (keyField.stringValue.length)
            return;
    }
    [prefs setBool:YES forKey:@"setup"];
    onboarding = NO;
    recording = NO;
    keyField.stringValue = @"";
    panel.contentView = pickerView;
    [self refresh];
    [panel makeFirstResponder:search];
}
- (BOOL)handle:(NSEvent *)event {
    if (modal || !panel.isKeyWindow)
        return NO;
    NSUInteger code = event.keyCode, flags = event.modifierFlags;
    NSString *key = event.charactersIgnoringModifiers.lowercaseString;
    if (recording) {
        if (code == kVK_Escape) {
            recording = NO;
            recorder.title = [prefs stringForKey:@"shortcut"];
            shortcutNotice.stringValue = hotkey ? @"" : @"Shortcut unavailable. Choose another.";
            return YES;
        }
        UInt32 mods = 0;
        NSMutableString *name = [NSMutableString string];
        if (flags & NSEventModifierFlagControl) {
            mods |= controlKey;
            [name appendString:@"⌃ "];
        }
        if (flags & NSEventModifierFlagOption) {
            mods |= optionKey;
            [name appendString:@"⌥ "];
        }
        if (flags & NSEventModifierFlagShift) {
            mods |= shiftKey;
            [name appendString:@"⇧ "];
        }
        if (flags & NSEventModifierFlagCommand) {
            mods |= cmdKey;
            [name appendString:@"⌘ "];
        }
        if (!(mods & (controlKey | optionKey | cmdKey)) ||
            !(code == kVK_Space ||
              [key rangeOfCharacterFromSet:NSCharacterSet.alphanumericCharacterSet].location != NSNotFound)) {
            shortcutNotice.stringValue = @"Use a modifier with a letter, digit or Space.";
            return YES;
        }
        [name appendString:code == kVK_Space ? @"Space" : key.uppercaseString];
        if (![self bind:(UInt32)code mods:mods]) {
            shortcutNotice.stringValue = @"Shortcut already in use. Try another.";
            return YES;
        }
        [prefs setInteger:code forKey:@"code"];
        [prefs setInteger:mods forKey:@"mods"];
        [prefs setObject:name forKey:@"shortcut"];
        recording = NO;
        recorder.title = name;
        shortcutNotice.stringValue = @"Shortcut saved.";
        return YES;
    }
    if (flags & NSEventModifierFlagCommand) {
        if ([key isEqual:@","]) {
            [self showSettings];
            return YES;
        }
        if ([key isEqual:@"q"]) {
            [self quit];
            return YES;
        }
        if ([key isEqual:@"o"] && panel.contentView == pickerView) {
            [self choose];
            return YES;
        }
        if ([@[ @"a", @"c", @"x", @"v", @"z" ] containsObject:key]) {
            NSDictionary *actions =
                @{@"a" : @"selectAll:", @"c" : @"copy:", @"x" : @"cut:", @"v" : @"paste:", @"z" : @"undo:"};
            return [NSApp sendAction:NSSelectorFromString(actions[key]) to:nil from:self];
        }
        return NO;
    }
    if (panel.contentView == settings) {
        if (code == kVK_Escape || code == kVK_Return) {
            if (code == kVK_Escape)
                keyField.stringValue = @"";
            if (code == kVK_Return && keyField.stringValue.length)
                [self storeKey];
            else
                [self done];
            return YES;
        }
        return NO;
    }
    if (code == kVK_Escape) {
        [self hide];
        return YES;
    }
    if (code == kVK_Return || code == kVK_ANSI_KeypadEnter) {
        if (tiles.count)
            [self pick:tiles[selected]];
        return YES;
    }
    if (code >= 123 && code <= 126 && !(flags & (NSEventModifierFlagOption | NSEventModifierFlagShift))) {
        selected = quip_navigate(selected, tiles.count, 4, code, localCount);
        [self highlight:YES];
        return YES;
    }
    return NO;
}
@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        __attribute__((objc_precise_lifetime)) Quip *controller = [Quip new];
        app.delegate = controller;
        [app run];
    }
    return 0;
}
