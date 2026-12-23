const std = @import("std");
const rl = @import("raylib");

pub const Button = enum { left, right, middle };

pub const Event = union(enum) {
    key: struct { key: c_int, shift: bool },
    char: u21,
    down: struct { button: Button, x: f32, y: f32 },
    up: struct { button: Button, x: f32, y: f32 },
    wheel: f32,
    motion: struct { x: f32, y: f32 },
    quit,
};

const repeat_keys = [_]c_int{
    rl.KEY_LEFT, rl.KEY_RIGHT, rl.KEY_UP, rl.KEY_DOWN,    rl.KEY_BACKSPACE,
    rl.KEY_J,    rl.KEY_K,     rl.KEY_E,  rl.KEY_PAGE_UP, rl.KEY_PAGE_DOWN,
};

const buttons = [_]struct { b: Button, rl: c_int }{
    .{ .b = .left, .rl = rl.MOUSE_BUTTON_LEFT },
    .{ .b = .right, .rl = rl.MOUSE_BUTTON_RIGHT },
    .{ .b = .middle, .rl = rl.MOUSE_BUTTON_MIDDLE },
};

pub fn shiftDown() bool {
    return rl.IsKeyDown(rl.KEY_LEFT_SHIFT) or rl.IsKeyDown(rl.KEY_RIGHT_SHIFT);
}

pub const Queue = struct {
    buf: [128]Event = undefined,
    n: usize = 0,

    fn add(q: *Queue, e: Event) void {
        if (q.n < q.buf.len) {
            q.buf[q.n] = e;
            q.n += 1;
        }
    }

    pub fn events(q: *const Queue) []const Event {
        return q.buf[0..q.n];
    }
};

pub fn poll(q: *Queue) void {
    q.n = 0;
    if (rl.WindowShouldClose()) q.add(.quit);
    const shift = shiftDown();
    const m = rl.GetMousePosition();
    const d = rl.GetMouseDelta();
    if (d.x != 0 or d.y != 0) q.add(.{ .motion = .{ .x = m.x, .y = m.y } });
    for (buttons) |b| {
        if (rl.IsMouseButtonPressed(b.rl)) q.add(.{ .down = .{ .button = b.b, .x = m.x, .y = m.y } });
        if (rl.IsMouseButtonReleased(b.rl)) q.add(.{ .up = .{ .button = b.b, .x = m.x, .y = m.y } });
    }
    const w = rl.GetMouseWheelMove();
    if (w != 0) q.add(.{ .wheel = w });
    while (true) {
        const k = rl.GetKeyPressed();
        if (k == 0) break;
        q.add(.{ .key = .{ .key = k, .shift = shift } });
    }
    for (repeat_keys) |k| {
        if (rl.IsKeyPressedRepeat(k)) q.add(.{ .key = .{ .key = k, .shift = shift } });
    }
    while (true) {
        const ch = rl.GetCharPressed();
        if (ch <= 0) break;
        q.add(.{ .char = @intCast(ch) });
    }
}

pub const Step = enum { none, minus, plus };

pub fn charStep(ch: u21) struct { step: Step, mult: f32 } {
    const shift = shiftDown();
    return switch (ch) {
        '-' => .{ .step = .minus, .mult = if (shift) 10 else 1 },
        '_' => .{ .step = .minus, .mult = 10 },
        '=', '+' => .{ .step = .plus, .mult = if (shift) 10 else 1 },
        '*' => .{ .step = .plus, .mult = 10 },
        else => .{ .step = .none, .mult = 1 },
    };
}
