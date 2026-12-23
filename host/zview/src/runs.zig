const std = @import("std");
const c = @import("c");
const rl = @import("raylib");
const ui = @import("ui.zig");
const input = @import("input.zig");
const fmt = @import("fmt.zig");
const source = @import("source.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const RunInfo = struct {
    path: fmt.Text(512) = .{},
    name: fmt.Text(64) = .{},
    algo: [c.RUNLOG_NAME_LEN]u8 = @splat(0),
    note: [64]u8 = @splat(0),
    frames: u32 = 0,
    dur_s: f32 = 0,
    mtime_s: i64 = 0,
    has_csv: bool = false,
};

fn readInfo(io: Io, ri: *RunInfo) !void {
    const f = try Io.Dir.cwd().openFile(io, ri.path.slice(), .{});
    defer f.close(io);
    var block: [source.header_bytes]u8 align(8) = undefined;
    if (try f.readPositionalAll(io, &block, 0) != block.len) return error.TooShort;
    const h = std.mem.bytesToValue(source.Header, block[0..@sizeOf(source.Header)]);
    if (h.magic != c.RUNLOG_MAGIC or h.version != c.RUNLOG_VERSION or h.record_bytes < @sizeOf(source.Record)) return error.NotARunLog;
    source.copyName(&ri.algo, source.cstr(&h.algo));
    source.copyName(&ri.note, source.cstr(&h.note));
    const size = try f.length(io);
    var n: u64 = if (size > h.header_bytes) (size - h.header_bytes) / h.record_bytes else 0;
    if (h.record_count != 0 and h.record_count < n) n = h.record_count;
    ri.frames = @intCast(n);
    if (n > 0) {
        var first: source.Record = undefined;
        var last: source.Record = undefined;
        const a = f.readPositionalAll(io, std.mem.asBytes(&first), c.runlog_record_offset(&h, 0)) catch 0;
        const b = f.readPositionalAll(io, std.mem.asBytes(&last), c.runlog_record_offset(&h, @intCast(n - 1))) catch 0;
        if (a == @sizeOf(source.Record) and b == @sizeOf(source.Record))
            ri.dur_s = @as(f32, @floatFromInt(last.t_us -% first.t_us)) / 1e6;
    }
}

fn newestFirst(_: void, a: RunInfo, b: RunInfo) bool {
    if (a.mtime_s != b.mtime_s) return a.mtime_s > b.mtime_s;
    return std.mem.order(u8, a.name.slice(), b.name.slice()) == .gt;
}

pub fn scan(gpa: Allocator, io: Io, list: *std.ArrayList(RunInfo), dir_path: []const u8) void {
    list.clearRetainingCapacity();
    var dir = Io.Dir.cwd().openDir(io, dir_path, .{ .iterate = true }) catch return;
    defer dir.close(io);
    var it = dir.iterate();
    while (it.next(io) catch null) |e| {
        if (std.ascii.endsWithIgnoreCase(e.name, ".log") == false) continue;
        var ri: RunInfo = .{};
        ri.path.print("{s}/{s}", .{ dir_path, e.name });
        ri.name.set(e.name[0 .. e.name.len - 4]);
        const p = ri.path.slice();
        const st = Io.Dir.cwd().statFile(io, p, .{}) catch continue;
        if (st.kind != .file) continue;
        ri.mtime_s = @intCast(@divFloor(st.mtime.nanoseconds, std.time.ns_per_s));
        var cb: [530]u8 = undefined;
        const csv_path = fmt.str(&cb, "{s}.csv", .{p[0 .. p.len - 4]});
        ri.has_csv = if (Io.Dir.cwd().statFile(io, csv_path, .{})) |_| true else |_| false;
        readInfo(io, &ri) catch continue;
        list.append(gpa, ri) catch return;
    }
    std.mem.sort(RunInfo, list.items, {}, newestFirst);
}

pub fn sameFile(io: Io, a: []const u8, b: []const u8) bool {
    if (a.len == 0 or b.len == 0) return false;
    var ba: [std.fs.max_path_bytes]u8 = undefined;
    var bb: [std.fs.max_path_bytes]u8 = undefined;
    const na = Io.Dir.cwd().realPathFile(io, a, &ba) catch return std.mem.eql(u8, a, b);
    const nb = Io.Dir.cwd().realPathFile(io, b, &bb) catch return std.mem.eql(u8, a, b);
    return std.mem.eql(u8, ba[0..na], bb[0..nb]);
}

pub const For = enum { a, b };
pub const menu_rows = 40;

pub const Picked = struct { path: []const u8, for_: For };

pub const Menu = struct {
    list: std.ArrayList(RunInfo) = .empty,
    open: bool = false,
    for_: For = .a,
    n_extra: usize = 1,
    hover: usize = 0,
    first: usize = 0,
    box_a: ui.Rect = std.mem.zeroes(ui.Rect),
    box_b: ui.Rect = std.mem.zeroes(ui.Rect),
    area: ui.Rect = std.mem.zeroes(ui.Rect),
    item: [menu_rows]ui.Rect = undefined,
    rows: usize = 0,

    pub fn deinit(m: *Menu, gpa: Allocator) void {
        m.list.deinit(gpa);
    }

    fn entries(m: *const Menu) usize {
        return m.n_extra + m.list.items.len;
    }

    pub fn openFor(m: *Menu, gpa: Allocator, io: Io, for_: For, current: []const u8) void {
        scan(gpa, io, &m.list, "runs");
        m.open = true;
        m.for_ = for_;
        m.n_extra = 1;
        m.hover = 0;
        for (m.list.items, 0..) |*r, i| {
            if (sameFile(io, r.path.slice(), current)) m.hover = m.n_extra + i;
        }
        m.first = if (m.hover > menu_rows / 2) m.hover - menu_rows / 2 else 0;
    }

    fn entryPath(m: *const Menu, i: usize) []const u8 {
        return if (i < m.n_extra) "" else m.list.items[i - m.n_extra].path.slice();
    }

    fn clampFirst(m: *Menu, rows: usize) void {
        const n = m.entries();
        if (m.first + rows > n) m.first = if (n > rows) n - rows else 0;
    }

    pub fn event(m: *Menu, gpa: Allocator, io: Io, e: input.Event, b_allowed: bool, a_path: []const u8, b_path: []const u8, picked: *?Picked) bool {
        picked.* = null;
        const n = m.entries();
        if (m.open) {
            const rows = @max(m.rows, 1);
            switch (e) {
                .motion => |mo| {
                    for (0..m.rows) |i| {
                        if (ui.inRect(m.item[i], mo.x, mo.y)) m.hover = m.first + i;
                    }
                    return true;
                },
                .down => |b| {
                    if (b.button == .left) {
                        for (0..m.rows) |i| {
                            if (ui.inRect(m.item[i], b.x, b.y)) picked.* = .{ .path = m.entryPath(m.first + i), .for_ = m.for_ };
                        }
                    }
                    m.open = false;
                    return true;
                },
                .wheel => |w| {
                    if (w < 0) m.first += 3 else m.first -|= 3;
                    m.clampFirst(rows);
                    return true;
                },
                .up, .char => return true,
                .key => |k| {
                    const key = k.key;
                    if (key == rl.KEY_UP) m.hover = (m.hover + n - 1) % n;
                    if (key == rl.KEY_DOWN) m.hover = (m.hover + 1) % n;
                    if (key == rl.KEY_PAGE_UP) m.hover -|= rows;
                    if (key == rl.KEY_PAGE_DOWN) m.hover = @min(n - 1, m.hover + rows);
                    if (key == rl.KEY_HOME) m.hover = 0;
                    if (key == rl.KEY_END) m.hover = n - 1;
                    if (key == rl.KEY_ENTER or key == rl.KEY_KP_ENTER) {
                        picked.* = .{ .path = m.entryPath(m.hover), .for_ = m.for_ };
                        m.open = false;
                    }
                    if (key == rl.KEY_ESCAPE or key == rl.KEY_O or key == rl.KEY_B) m.open = false;
                    if (m.hover < m.first) m.first = m.hover;
                    if (m.hover >= m.first + rows) m.first = m.hover - rows + 1;
                    return true;
                },
                else => return false,
            }
        }
        if (e == .down and e.down.button == .left) {
            if (ui.inRect(m.box_a, e.down.x, e.down.y)) {
                m.openFor(gpa, io, .a, a_path);
                return true;
            }
            if (b_allowed and ui.inRect(m.box_b, e.down.x, e.down.y)) {
                m.openFor(gpa, io, .b, b_path);
                return true;
            }
        }
        return false;
    }

    pub fn drawList(m: *Menu, io: Io, x: f32, x_right: f32, bottom: f32, a_path: []const u8, b_path: []const u8, live_port: []const u8) void {
        if (m.open == false) return;
        const box = if (m.for_ == .a) m.box_a else m.box_b;
        const ih = ui.line_h + 4;
        const n = m.entries();
        const top = box.y + box.height;
        const fit: i32 = @intFromFloat((bottom - top - 8 - 2 * ui.line_h) / ih);
        const rows: usize = @max(1, @min(@min(@as(usize, @intCast(@max(fit, 1))), n), menu_rows));
        m.clampFirst(rows);
        m.rows = rows;

        m.area = ui.rect(box.x, top, box.width, ih * @as(f32, @floatFromInt(rows)) + 8 + ui.line_h * 2);
        ui.fillRect(m.area, ui.surface_low);
        ui.frame(m.area, ui.line_col);

        var lb: [160]u8 = undefined;
        var rb: [64]u8 = undefined;
        const current = if (m.for_ == .a) a_path else b_path;
        for (0..rows) |row| {
            const i = m.first + row;
            m.item[row] = ui.rect(m.area.x + 1, m.area.y + 2 + ih * @as(f32, @floatFromInt(row)), m.area.width - 2, ih);
            if (i == m.hover) ui.fillRect(m.item[row], ui.hover);
            const ty = m.item[row].y + 3;
            if (i < m.n_extra) {
                const l = if (m.for_ == .a) fmt.str(&lb, "live  {s}", .{live_port}) else "none";
                ui.text(x, ty, ui.muted, l);
                if (current.len == 0) ui.textRight(x_right, ty, ui.amber, "*");
                continue;
            }
            const ri = &m.list.items[i - m.n_extra];
            const algo = source.cstr(&ri.algo);
            const right = fmt.str(&rb, "{d:>6.1} s  {s:<10}", .{ ri.dur_s, fmt.clip(if (algo.len > 0) algo else "?", 10) });
            const rw = ui.textWidth(right) + 14;
            const max_chars: i32 = @as(i32, @intFromFloat((x_right - x - rw) / ui.char_w)) - 1;
            ui.text(x, ty, ui.text_col, fmt.clip(ri.name.slice(), max_chars));
            ui.textRight(x_right - 14, ty, ui.muted, right);
            if (sameFileCached(io, ri.path.slice(), current)) ui.textRight(x_right, ty, ui.amber, "*");
        }

        const dy = m.area.y + 6 + ih * @as(f32, @floatFromInt(rows));
        ui.hline(m.area.x + 4, m.area.x + m.area.width - 4, dy - 2, ui.line_soft);
        if (n == m.n_extra) {
            ui.text(x, dy + 2, ui.faint, "no run logs in runs/");
        } else if (m.hover >= m.n_extra and m.hover < n) {
            const ri = &m.list.items[m.hover - m.n_extra];
            var wb: [32]u8 = undefined;
            const when = formatTime(&wb, ri.mtime_s);
            ui.text(x, dy + 2, ui.muted, fmt.str(&lb, "{d} frames  {s}{s}", .{ ri.frames, when, if (ri.has_csv) "  + csv" else "" }));
            const max_chars: i32 = @intFromFloat((x_right - x) / ui.char_w);
            const note = source.cstr(&ri.note);
            ui.text(x, dy + 2 + ui.line_h, ui.faint, fmt.clip(if (note.len > 0) note else "(no note)", max_chars));
        } else {
            ui.text(x, dy + 2, ui.faint, fmt.str(&lb, "{d} runs, newest first", .{m.list.items.len}));
        }
    }
};

fn sameFileCached(io: Io, a: []const u8, b: []const u8) bool {
    if (a.len == 0 or b.len == 0) return false;
    if (std.mem.eql(u8, a, b)) return true;
    return sameFile(io, a, b);
}

pub fn drawBox(box: *ui.Rect, x: f32, x_right: f32, y: f32, label: []const u8, txt: []const u8, text_color: ui.Color, right: ?[]const u8, open: bool) f32 {
    box.* = ui.rect(x - 6, y - 4, x_right - x + 12, ui.line_h + 6);
    ui.fillRect(box.*, if (open) ui.hover else ui.raised);
    ui.frame(box.*, if (open) ui.amber else ui.line_col);
    const lw = ui.textWidth("A ");
    ui.text(x, y, ui.faint, label);
    var rw: f32 = 0;
    if (right) |r| {
        ui.textRight(x_right - 22, y, ui.muted, r);
        rw = ui.textWidth(r) + 12;
    }
    const max_chars: i32 = @intFromFloat((x_right - 22 - x - lw - rw) / ui.char_w);
    ui.text(x + lw, y, text_color, fmt.clip(txt, max_chars));
    ui.arrowDown(x_right - 6, y + ui.line_h / 2 - 2, 10, ui.text_col);
    return y + ui.line_h + 8;
}

fn formatTime(buf: []u8, t: i64) []const u8 {
    var tt: c.time_t = @intCast(t);
    var tm: c.struct_tm = undefined;
    if (c.localtime_r(&tt, &tm) == null) return "?";
    return fmt.str(buf, "{d:0>2}-{d:0>2} {d:0>2}:{d:0>2}", .{
        @as(u32, @intCast(tm.tm_mon + 1)), @as(u32, @intCast(tm.tm_mday)), @as(u32, @intCast(tm.tm_hour)), @as(u32, @intCast(tm.tm_min)),
    });
}
