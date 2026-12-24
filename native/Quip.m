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
static NSTextField *label(NSView *view, NSRect frame, NSString *text, CGFloat size, NSColor *colour) {
    NSTextField *field = [NSTextField labelWithString:text];
    field.frame = frame;
    field.font = [NSFont systemFontOfSize:size weight:NSFontWeightMedium];
    field.textColor = colour;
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
    NSTextField *search, *footer, *notice;
    NSSecureTextField *keyField;
    NSButton *recorder;
    NSMutableArray<NSButton *> *tabs, *tiles;
    Library *library;
    MemeStack *cloud;
    NSArray *results;
    NSUInteger selected, tab;
    BOOL recording, modal, onboarding;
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
        [panel makeFirstResponder:search];
        [search selectText:nil];
    }
}
- (void)toggle:(id)sender {
    if (modal)
        return;
    if (panel.isVisible)
        [self hide];
    else
        [self show:sender != nil];
}
- (void)hide {
    [debounce invalidate];
    [cloud cancel];
    recording = NO;
    keyField.stringValue = @"";
    [panel orderOut:nil];
    if (onboarding)
        [self showSettings];
    if (!onboarding) {
        panel.contentView = pickerView;
        search.stringValue = @"";
        tab = 0;
        [self refresh];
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
    v.layer.backgroundColor = [NSColor colorWithSRGBRed:.105 green:.106 blue:.122 alpha:.99].CGColor;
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
    NSArray *titles = @[ @"Library", @"Favourites", @"MemeStack" ];
    NSArray *icons = @[ @"square.grid.2x2", @"star", @"globe" ];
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
    [self refresh];
}
- (void)switchTab:(NSButton *)sender {
    tab = sender.tag;
    [self refresh];
    [panel makeFirstResponder:search];
}
- (void)controlTextDidChange:(NSNotification *)n {
    if (n.object == search)
        [self refresh];
}
- (void)libraryUpdated:(NSString *)message {
    if (tab == 2)
        return;
    [self refresh];
    if (message)
        footer.stringValue = message;
}
- (void)refresh {
    [debounce invalidate];
    [cloud cancel];
    for (NSButton *b in tabs) {
        b.contentTintColor = b.tag == tab ? accent : muted;
        b.layer.backgroundColor = b.tag == tab ? [accent colorWithAlphaComponent:.11].CGColor : nil;
    }
    search.placeholderString = tab == 2 ? @"Search MemeStack…" : @"Search your memes…";
    NSString *q =
        [search.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (tab != 2) {
        [self render:[library matches:q favourites:tab == 1]
               empty:q.length ? @"No matching memes"
                     : tab    ? @"No favourites yet"
                              : @"Your meme library"];
        return;
    }
    if (!cloud.hasKey) {
        [self render:@[] empty:@"Connect MemeStack"];
        return;
    }
    if (!q.length) {
        [self render:@[] empty:@"Describe a reaction"];
        return;
    }
    [self render:@[] empty:@"Searching MemeStack…"];
    debounce =
        [NSTimer scheduledTimerWithTimeInterval:.5
                                        repeats:NO
                                          block:^(NSTimer *timer) {
                                              [self->cloud search:q
                                                       completion:^(NSArray *items, NSString *message) {
                                                           [self render:items empty:message];
                                                       }];
                                          }];
}
- (void)render:(NSArray *)items empty:(NSString *)message {
    results = items;
    selected = 0;
    grid.subviews = @[];
    tiles = [NSMutableArray array];
    CGFloat height = tab == 2 ? 149 : 136;
    CGFloat contentHeight = MAX(279, ceil(items.count / 4.0) * height);
    scroll.hasVerticalScroller = contentHeight > 279;
    [grid setFrameSize:NSMakeSize(scroll.contentSize.width, contentHeight)];
    [grid scrollPoint:NSZeroPoint];
    footer.stringValue = tab == 2 ? @"MemeStack  ·  Online"
                                  : [NSString stringWithFormat:@"%lu %@  ·  %@", items.count,
                                                               items.count == 1 ? @"meme" : @"memes",
                                                               tab                         ? @"Favourites"
                                                               : search.stringValue.length ? @"Best matches"
                                                                                           : @"Most used"];
    if (!items.count) {
        BOOL start = !tab && !library.items.count,
             connect = [message isEqual:@"Connect MemeStack"] || [message hasPrefix:@"Check your MemeStack"];
        NSImageView *art = [NSImageView imageViewWithImage:symbol(start      ? @"photo.stack"
                                                                  : tab == 1 ? @"star"
                                                                             : @"text.magnifyingglass")];
        art.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:40
                                                                                  weight:NSFontWeightMedium];
        art.frame = NSMakeRect(230, 48, 76, 60);
        art.contentTintColor = accent;
        [grid addSubview:art];
        label(grid, NSMakeRect(8, 119, 520, 26), message, 18, NSColor.whiteColor).alignment =
            NSTextAlignmentCenter;
        NSString *hint = start      ? @"Drop still images here, or choose them from your Mac."
                         : connect  ? @"Add your own API key in Settings to search online."
                         : tab == 1 ? @"Right-click a meme in your library to favourite it."
                         : tab == 2 ? @"Search by situation, feeling or caption."
                                    : @"Try another phrase or import more images.";
        label(grid, NSMakeRect(8, 149, 520, 22), hint, 13, muted).alignment = NSTextAlignmentCenter;
        if (start || connect) {
            NSButton *b =
                button(grid, NSMakeRect(193, 188, 150, 34), start ? @"Import images" : @"Open Settings", nil,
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
        CGFloat x = 3 + i % 4 * stride, y = i / 4 * height + 2;
        NSButton *tile = button(grid, NSMakeRect(x, y, stride - 6, 128), @"", nil, @selector(pick:));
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
        if (tab == 2) {
            [cloud image:item[@"thumb"]
                completion:^(NSImage *image) {
                    tile.image = image ?: symbol(@"exclamationmark.triangle");
                }];
            NSButton *link =
                button(grid, NSMakeRect(x, y + 128, 128, 19), @"via MemeStack", nil, @selector(attribution:));
            link.tag = i;
            link.font = [NSFont systemFontOfSize:11];
        } else {
            NSMenu *menu = [NSMenu new];
            BOOL star = [item[@"star"] boolValue];
            for (NSString *title in @[
                     star ? @"Remove from Favourites" : @"Add to Favourites", @"Rename…",
                     @"Remove from Library…"
                 ]) {
                NSMenuItem *option = [menu addItemWithTitle:title action:@selector(edit:) keyEquivalent:@""];
                option.target = self;
                option.representedObject = item;
            }
            tile.menu = menu;
            if (star) {
                NSImageView *badge = [NSImageView imageViewWithImage:symbol(@"star.circle.fill")];
                badge.frame = NSMakeRect(101, 101, 22, 22);
                badge.contentTintColor = accent;
                [tile addSubview:badge];
            }
        }
    }
    [self highlight];
    [self loadVisibleImages];
}
- (void)loadVisibleImages {
    if (tab == 2)
        return;
    NSRect visible = NSInsetRect(scroll.contentView.bounds, 0, -136);
    for (NSButton *tile in tiles) {
        if (NSIntersectsRect(visible, tile.frame)) {
            tile.image = [library thumbnail:results[tile.tag]];
        } else
            tile.image = nil;
    }
}
- (void)highlight {
    for (NSButton *tile in tiles) {
        tile.layer.borderColor = accent.CGColor;
        tile.layer.borderWidth = tile.tag == selected ? 3 : 0;
        if (tile.tag == selected)
            [grid scrollRectToVisible:tile.frame];
    }
}
- (void)attribution:(NSButton *)b {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:results[b.tag][@"page"]]];
}
- (void)pick:(NSButton *)b {
    NSMutableDictionary *item = results[b.tag];
    if (tab == 2) {
        footer.stringValue = @"Downloading…";
        [cloud image:item[@"full"]
            completion:^(NSImage *image) {
                [self copyImage:image local:nil];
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
    tab = 0;
    search.stringValue = @"";
    [self refresh];
    footer.stringValue = @"Indexing images…";
    [library importFiles:files];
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
    if ([action.title hasSuffix:@"Favourites"]) {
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
            alert.informativeText = @"The original file will stay on your Mac.";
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
    label(settings, NSMakeRect(23, 82, 280, 21), @"Open Quip from anywhere", 14, NSColor.whiteColor);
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
    label(settings, NSMakeRect(23, 279, 510, 21), @"Optional. Only searches in the MemeStack tab go online.",
          13, muted);
    keyField = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(24, 310, 340, 29)];
    keyField.placeholderString =
        cloud.hasKey ? @"Saved in Keychain · Enter a replacement" : @"Paste your API key";
    keyField.bezelStyle = NSTextFieldRoundedBezel;
    [settings addSubview:keyField];
    button(settings, NSMakeRect(372, 308, 75, 30), @"Save", nil, @selector(storeKey)).contentTintColor =
        accent;
    button(settings, NSMakeRect(452, 308, 85, 30), @"Remove", nil, @selector(removeKey)).enabled =
        cloud.hasKey;
    notice = label(settings, NSMakeRect(23, 352, 513, 22),
                   hotkey ? @"" : @"Shortcut unavailable. Click the keyboard to choose another.", 13, accent);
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
        notice.stringValue = @"Set a working shortcut before hiding both icons.";
        return;
    }
    [prefs setBool:toggle.state forKey:key];
    [self visibility];
}
- (void)record {
    recording = YES;
    recorder.title = @"Press shortcut";
    notice.stringValue = @"Include Control, Option or Command. Esc cancels.";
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
            notice.stringValue = @"";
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
            notice.stringValue = @"Use a modifier with a letter, digit or Space.";
            return YES;
        }
        [name appendString:code == kVK_Space ? @"Space" : key.uppercaseString];
        if (![self bind:(UInt32)code mods:mods]) {
            notice.stringValue = @"Shortcut already in use. Try another.";
            return YES;
        }
        [prefs setInteger:code forKey:@"code"];
        [prefs setInteger:mods forKey:@"mods"];
        [prefs setObject:name forKey:@"shortcut"];
        recording = NO;
        recorder.title = name;
        notice.stringValue = @"Shortcut saved.";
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
        selected = quip_navigate(selected, tiles.count, 4, code);
        [self highlight];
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
