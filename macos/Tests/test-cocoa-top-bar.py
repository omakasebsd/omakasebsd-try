#!/usr/bin/env python3
"""Run the bar that immersive full screen shows at the top edge."""

from __future__ import annotations

import os
from pathlib import Path
import shlex
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]
PATCH = ROOT / "macos/patches/qemu-cocoa-top-bar.patch"
NOTCH_PATCH = ROOT / "macos/patches/qemu-cocoa-notch.patch"


def patched(patch: Path) -> str:
    """The patched side of every hunk: context and added lines."""
    lines = patch.read_text(encoding="utf-8").splitlines()
    body = lines[next(i for i, line in enumerate(lines) if line.startswith("@@")):]
    return "\n".join(line[1:] for line in body if line[:1] in (" ", "+"))


def block(text: str, start: str) -> str:
    """A definition (not a declaration): start, its body, its closing brace."""
    begin = text.index(start + "\n{")
    return text[begin: text.index("\n}\n", begin) + 3]


HARNESS = """
#import <AppKit/AppKit.h>
#include <stdio.h>
#include <stdlib.h>

#define COCOA_TOP_BAR_HEIGHT 28
#define COCOA_TOP_BAR_DWELL_SECONDS 0.05

static NSRect test_display = {{0, 0}, {1512, 982}};
static NSRect test_window = {{0, 0}, {1512, 982}};
static NSPoint test_mouse;
static NSUInteger test_buttons;
static CGFloat test_strip;
static bool test_active = true, test_key = true;

static CGFloat cocoa_notch_strip(NSScreen *screen) { return test_strip; }
static bool cocoa_head_window_is_key(void) { return test_key; }
static NSString *cocoa_product_name(void) { return @"Try OmakaseBSD"; }

%(edge)s

@interface QemuCocoaView : NSView
{
@public
    BOOL isMouseGrabbed;
    BOOL isAbsoluteEnabled;
    bool notchLeaving;
    bool immersive;
    NSView *topBar;
    NSButton *topBarButton;
    NSTextField *topBarTitle;
    NSTimer *topBarTimer;
    bool topBarDeclined;
}
- (void) updateTopBar;
- (void) declineTopBar;
- (void) layoutTopBar;
@end

@interface QemuCocoaTopBar : NSVisualEffectView
@end

@implementation QemuCocoaTopBar
%(click)s
@end

@implementation QemuCocoaView
- (bool) usesImmersivePointerTracking { return immersive; }
- (bool) coversNotch { return test_strip > 0; }
- (void) grabMouse { isMouseGrabbed = YES; }
- (void) ungrabMouse { isMouseGrabbed = NO; }

%(methods)s
@end

static QemuCocoaView *view;

static void check(bool ok, const char *what)
{
    if (!ok) {
        printf("failed: %%s\\n", what);
        exit(1);
    }
}

static bool shown(void) { return view->topBar && ![view->topBar isHidden]; }

/* Cocoa's top edge is the display's height; distances here count from it. */
static void move(CGFloat x, CGFloat from_top)
{
    test_mouse = NSMakePoint(x, NSMaxY(test_window) - from_top);
    [view updateTopBar];
}

static void wait_for_dwell(void)
{
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
}

static void rest_at_top(void)
{
    move(700, 300);
    move(700, 0);
    wait_for_dwell();
}

int main(void)
{
    NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];

    [NSApplication sharedApplication];
    view = [[QemuCocoaView alloc] initWithFrame:test_window];
    view->immersive = true;
    view->isAbsoluteEnabled = YES;
    view->isMouseGrabbed = YES;

    move(700, 0);
    check(!shown(), "the bar waits");
    move(700, 5);
    wait_for_dwell();
    check(!shown(), "a pointer that only passed the edge shows nothing");
    move(700, 13);
    wait_for_dwell();
    check(!shown(), "the guest's bar below the edge shows nothing");

    rest_at_top();
    check(shown(), "a pointer that rests at the edge shows the bar");
    check(!view->isMouseGrabbed, "the pointer is the Mac's on the bar");
    move(60, 20);
    check(shown(), "the bar stays under the pointer");
    move(60, 29);
    check(!shown(), "the bar goes when the pointer moves below it");
    check(view->isMouseGrabbed, "the pointer goes back to the guest");

    move(700, 0);
    [view declineTopBar];
    wait_for_dwell();
    check(!shown(), "a click at the edge is the guest's");
    move(705, 0);
    wait_for_dwell();
    check(!shown(), "no bar after a click until the pointer leaves the edge");
    rest_at_top();
    check(shown(), "the bar is back after the pointer left the edge");
    [(QemuCocoaTopBar *)view->topBar mouseDown:[NSEvent new]];
    check(!shown() && view->isMouseGrabbed, "a click beside the button dismisses the bar");

    move(700, 300);
    test_buttons = 1;
    move(700, 0);
    wait_for_dwell();
    check(!shown(), "a drag to the edge is the guest's");
    test_buttons = 0;
    move(701, 0);
    wait_for_dwell();
    check(!shown(), "a drop at the edge shows nothing");

    move(700, 300);
    move(700, 0);
    test_mouse.y = 100;
    wait_for_dwell();
    check(!shown(), "the pointer's place is checked again after the wait");
    test_mouse.y = 982 + 300;
    [view updateTopBar];
    wait_for_dwell();
    check(!shown(), "a pointer on a display above shows nothing");

    test_window.size.height = 950;
    test_mouse = NSMakePoint(700, 982);
    [view updateTopBar];
    wait_for_dwell();
    check(shown(), "the black strip above a window below the housing counts as the edge");
    test_window.size.height = 982;

    rest_at_top();
    test_active = false;
    [view updateTopBar];
    check(!shown() && !view->isMouseGrabbed, "another app takes the bar away and keeps the pointer");
    test_active = true;
    rest_at_top();
    view->notchLeaving = true;
    [view updateTopBar];
    check(!shown() && !view->isMouseGrabbed, "the way out of full screen takes the bar away");
    view->notchLeaving = false;

    test_key = false;
    rest_at_top();
    check(!shown(), "no bar without the keyboard");
    test_key = true;
    view->immersive = false;
    rest_at_top();
    check(!shown(), "no bar in a window or in non-immersive full screen");
    view->immersive = true;

    view->isAbsoluteEnabled = NO;
    view->isMouseGrabbed = YES;
    rest_at_top();
    check(!shown(), "a captured relative pointer is not at the edge");
    view->isMouseGrabbed = NO;
    rest_at_top();
    check(shown(), "a released one is");
    move(700, 300);
    check(!shown() && !view->isMouseGrabbed, "and stays released");
    view->isAbsoluteEnabled = YES;

    /* The guest at half the size of the window, letterboxed. */
    [view setBounds:NSMakeRect(-10, -5, 756, 491)];
    rest_at_top();
    NSRect bar = [view->topBar convertRect:[view->topBar bounds] toView:nil];
    NSRect button = [view->topBarButton convertRect:[view->topBarButton bounds] toView:nil];
    check(NSEqualRects(bar, NSMakeRect(0, 954, 1512, 28)), "the bar is in points at the top");
    check(fabs(NSWidth(button) - NSWidth([view->topBarButton frame])) < 0.01, "so is its button");
    check(NSMinX(button) > 128 && NSMaxX(button) < 600,
          "the button is clear of the corner and of the housing");
    check([view->topBarButton action] == @selector(doToggleFullScreen:),
          "the button leaves full screen");
    test_strip = 32;
    [view layoutTopBar];
    check(NSHeight([view->topBar bounds]) == 32, "the bar is as tall as the camera strip");

    puts("ok");
    [pool release];
    return 0;
}
"""


class CocoaTopBarTests(unittest.TestCase):
    def test_bar_waits_yields_and_leaves(self) -> None:
        text = patched(PATCH)
        methods = "\n".join(block(text, start) for start in (
            "- (bool) pointerWithinTop:(CGFloat)reach",
            "- (void) updateTopBar",
            "- (void) declineTopBar",
            "- (void) showTopBar",
            "- (void) layoutTopBar",
        ))
        for real, fake in (
            ("[[[self window] screen] frame]", "test_display"),
            ("[[self window] frame]", "test_window"),
            ("[NSEvent mouseLocation]", "test_mouse"),
            ("[NSEvent pressedMouseButtons]", "test_buttons"),
            ("[NSApp isActive]", "test_active"),
        ):
            self.assertIn(real, methods)
            methods = methods.replace(real, fake)
        source = HARNESS % {
            "edge": block(patched(NOTCH_PATCH),
                          "static CGFloat cocoa_edge_distance(NSPoint point, NSRect frame, NSRectEdge edge)"),
            "click": block(text, "- (void) mouseDown:(NSEvent *)event"),
            "methods": methods,
        }
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "top-bar.m"
            binary = Path(directory) / "top-bar"
            path.write_text(source, encoding="utf-8")
            compiler = shlex.split(os.environ.get("CC", "cc"))
            subprocess.run(
                compiler + ["-fno-objc-arc", "-mmacosx-version-min=15.0", "-Wall", "-Wextra", "-Werror",
                            "-Wno-unused-parameter", "-Wno-undeclared-selector", str(path),
                            "-framework", "AppKit", "-o", str(binary)],
                check=True,
            )
            result = subprocess.run([str(binary)], capture_output=True, text=True)
            self.assertEqual((result.returncode, result.stdout), (0, "ok\n"), result.stderr)

    def test_every_pointer_event_and_way_out_reaches_the_bar(self) -> None:
        text = patched(PATCH)
        for handler in ("mouseMoved", "mouseDragged"):
            self.assertIn(f"- (void) {handler}:(NSEvent *)event\n{{\n    [self updateNotchReveal];\n"
                          "    [self updateTopBar];\n", text)
        # The first click or drag has to stop the wait before the guest gets it.
        for button in ("LEFT", "RIGHT", "MIDDLE"):
            self.assertIn("    [self declineTopBar];\n"
                          f"    [self handleMouseEvent:event button:INPUT_BUTTON_{button} down:true];", text)
        self.assertIn("        [self ungrabMouse];\n    }\n    [self updateTopBar];\n}\n", text)
        # The pointer coming in from the strip above must not go to the guest.
        self.assertIn("(!topBar || [topBar isHidden])", block(text, "- (void) mouseEntered:(NSEvent *)event"))
        # Leaving full screen, another window and another app.
        self.assertIn("    notchLeaving = leaving;\n    notchReveal = COCOA_REVEAL_NONE;\n"
                      "    [self updateNotchLevel];\n    [self updateTopBar];\n", text)
        self.assertEqual(text.count("[heads[i].view updateTopBar];"), 2)


if __name__ == "__main__":
    unittest.main()
