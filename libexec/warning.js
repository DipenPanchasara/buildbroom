#!/usr/bin/osascript -l JavaScript

// Full-screen warning shown before the scheduled cleanup closes Xcode.
// It covers every screen, counts down, and waits for a choice.
//
// Usage: osascript -l JavaScript libexec/warning.js [seconds] [message] [--render file.png]
//
// Exit code (read by run.sh):
//   0   the countdown ended, or "Start now" was pressed: go ahead
//   10  "Postpone": try again later
//   11  "Skip this run": do not clean up Xcode until the next run
//   1   the warning could not be shown (the caller falls back to a notification)
//
// Esc and Return do nothing on purpose, so the warning is not dismissed by accident.
// --render writes a picture of the layout to a file and shows nothing on screen (for checking it).

ObjC.import('Cocoa');
ObjC.import('stdlib');

function run(argv) {
    var total = parseInt(argv[0] || '120', 10);
    var detail = argv[1] || 'Xcode will close so old build files can be removed. Save your work now.';
    var renderPath = argv[2] === '--render' ? argv[3] : null;
    var remaining = total;
    var windows = [];
    var labels = [];

    ObjC.registerSubclass({
        name: 'BBChoiceHandler',
        methods: {
            'startNow:': { types: ['void', ['id']], implementation: function () { $.exit(0); } },
            'postpone:': { types: ['void', ['id']], implementation: function () { $.exit(10); } },
            'skip:':     { types: ['void', ['id']], implementation: function () { $.exit(11); } }
        }
    });
    var handler = $.BBChoiceHandler.alloc.init;

    function label(string, size, bold, alpha, width) {
        var field = $.NSTextField.wrappingLabelWithString($(string));
        field.setAlignment($.NSTextAlignmentCenter);
        field.setTextColor($.NSColor.colorWithCalibratedWhiteAlpha(1, alpha));
        field.setFont(bold ? $.NSFont.boldSystemFontOfSize(size) : $.NSFont.systemFontOfSize(size));
        field.setPreferredMaxLayoutWidth(width);
        field.setTranslatesAutoresizingMaskIntoConstraints(false);
        return field;
    }

    function button(title, action) {
        var b = $.NSButton.buttonWithTitleTargetAction($(title), handler, action);
        b.setBezelStyle($.NSBezelStyleRounded);
        b.setTranslatesAutoresizingMaskIntoConstraints(false);
        return b;
    }

    function clock(seconds) {
        var m = Math.floor(seconds / 60), s = seconds % 60;
        return m + ':' + (s < 10 ? '0' : '') + s;
    }

    // Puts a view at (dx, dy) from the middle of its window; dy grows downwards. Width is a limit.
    function place(parent, child, dx, dy, width) {
        parent.addSubview(child);
        child.centerXAnchor.constraintEqualToAnchorConstant(parent.centerXAnchor, dx).setActive(true);
        child.centerYAnchor.constraintEqualToAnchorConstant(parent.centerYAnchor, dy).setActive(true);
        child.widthAnchor.constraintLessThanOrEqualToConstant(width).setActive(true);
    }

    // One window for one screen. Everything inside is centred by layout rules, not by arithmetic
    // on the screen position, so it stays in the middle whatever the screen's size or position.
    function build(screen) {
        var frame = screen.frame;
        var width = Math.min(frame.size.width - 120, 900);
        var win = $.NSWindow.alloc.initWithContentRectStyleMaskBackingDeferScreen(
            frame, $.NSWindowStyleMaskBorderless, $.NSBackingStoreBuffered, false, screen);
        win.setFrameDisplay(frame, false);
        win.setLevel($.CGShieldingWindowLevel());
        win.setOpaque(false);
        win.setBackgroundColor($.NSColor.colorWithCalibratedWhiteAlpha(0.05, 0.96));
        win.setReleasedWhenClosed(false);
        win.setCollectionBehavior($.NSWindowCollectionBehaviorCanJoinAllSpaces |
                                  $.NSWindowCollectionBehaviorFullScreenAuxiliary);
        var view = win.contentView;
        view.setWantsLayer(true);

        var iconPath = ObjC.unwrap($.NSHomeDirectory()) + '/Applications/BuildBroom.app/Contents/Resources/AppIcon.icns';
        var icon = $.NSImage.alloc.initWithContentsOfFile($(iconPath));
        if (!icon.isNil()) {
            icon.setSize($.NSMakeSize(96, 96));
            var iconView = $.NSImageView.imageViewWithImage(icon);
            iconView.setTranslatesAutoresizingMaskIntoConstraints(false);
            place(view, iconView, 0, -200, 96);
        }
        var title = label('BuildBroom', 48, true, 1, width);
        var message = label(detail, 20, false, 0.85, width);
        var clockLabel = label(clock(remaining), 72, true, 1, width);
        labels.push(clockLabel);
        // Each item is tied to the middle of the window, so nothing depends on where the screen sits.
        place(view, title, 0, -110, width);
        place(view, message, 0, -50, width);
        place(view, clockLabel, 0, 30, width);
        place(view, button('Start now', 'startNow:'), -186, 120, 170);
        place(view, button('Postpone 1 hour', 'postpone:'), 0, 120, 170);
        place(view, button('Skip this run', 'skip:'), 186, 120, 170);
        view.layoutSubtreeIfNeeded;
        return win;
    }

    $.NSApplication.sharedApplication;
    $.NSApp.setActivationPolicy($.NSApplicationActivationPolicyAccessory);

    var screens = $.NSScreen.screens;
    if (screens.count === 0) { return $.exit(1); }
    for (var i = 0; i < screens.count; i++) { windows.push(build(screens.objectAtIndex(i))); }

    if (renderPath) {
        // A picture of the first window's content on a dark background; nothing is shown on screen.
        // Dark, so the button titles show on the dark background.
        windows[0].setAppearance($.NSAppearance.appearanceNamed($.NSAppearanceNameDarkAqua));
        var view = windows[0].contentView;
        var size = view.bounds.size;
        var image = $.NSImage.alloc.initWithSize(size);
        image.lockFocus;
        $.NSColor.colorWithCalibratedWhiteAlpha(0.05, 1).set;
        $.NSBezierPath.fillRect(view.bounds);
        var rep = view.bitmapImageRepForCachingDisplayInRect(view.bounds);
        view.cacheDisplayInRectToBitmapImageRep(view.bounds, rep);
        // Drawn over the dark fill; a plain drawInRect would replace it with transparency.
        rep.drawInRectFromRectOperationFractionRespectFlippedHints(
            view.bounds, $.NSZeroRect, $.NSCompositingOperationSourceOver, 1, false, $());
        image.unlockFocus;
        var png = $.NSBitmapImageRep.imageRepWithData(image.TIFFRepresentation)
            .representationUsingTypeProperties($.NSBitmapImageFileTypePNG, $());
        png.writeToFileAtomically($(renderPath), true);
        return $.exit(0);
    }

    for (var j = 0; j < windows.length; j++) { windows[j].makeKeyAndOrderFront(null); }
    $.NSApp.activateIgnoringOtherApps(true);

    $.NSTimer.scheduledTimerWithTimeIntervalRepeatsBlock(1, true, function () {
        remaining -= 1;
        if (remaining <= 0) { $.exit(0); }
        for (var k = 0; k < labels.length; k++) { labels[k].setStringValue($(clock(remaining))); }
    });

    $.NSApp.run;
}
