const std = @import("std");
const c = @import("c");
const rl = @import("raylib");
const ui = @import("ui.zig");
const input = @import("input.zig");
const fmt = @import("fmt.zig");
const source = @import("source.zig");
const tune = @import("tune.zig");

const config_path = "params/viewer.txt";
const log = std.log.scoped(.runs);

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
    dir: fmt.Text(512) = .init("runs"),
    edit: fmt.Text(512) = .{},
    editing: bool = false,
    dir_bad: bool = false,
    dir_row: ui.Rect = std.mem.zeroes(ui.Rect),
    home: []const u8 = "",

    pub fn deinit(m: *Menu, gpa: Allocator) void {
        m.list.deinit(gpa);
    }

    fn entries(m: *const Menu) usize {
        return m.n_extra + m.list.items.len;
    }

    pub fn openFor(m: *Menu, gpa: Allocator, io: Io, for_: For, current: []const u8) void {
        scan(gpa, io, &m.list, m.dir.slice());
        m.open = true;
        m.editing = false;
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
        if (m.open and m.editing) {
            switch (e) {
                .char => |ch| {
                    if (ch >= ' ' and ch < 127 and m.edit.len < m.edit.buf.len) {
                        m.edit.buf[m.edit.len] = @intCast(ch);
                        m.edit.len += 1;
                        m.dir_bad = false;
                    }
                    return true;
                },
                .key => |k| {
                    switch (k.key) {
                        rl.KEY_BACKSPACE => {
                            m.edit.len -|= 1;
                            m.dir_bad = false;
                        },
                        rl.KEY_ENTER, rl.KEY_KP_ENTER => m.applyEdit(gpa, io),
                        rl.KEY_ESCAPE => m.editing = false,
                        rl.KEY_TAB => m.complete(io),
                        else => {},
                    }
                    return true;
                },
                .down => m.editing = false,
                else => return true,
            }
        }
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
                    if (b.button == .left and ui.inRect(m.dir_row, b.x, b.y)) {
                        m.startEdit();
                        return true;
                    }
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
                    if (key == rl.KEY_TAB or key == rl.KEY_F) m.startEdit();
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

        m.area = ui.rect(box.x, top, box.width, ih * @as(f32, @floatFromInt(rows + 1)) + 10 + ui.line_h * 2);
        ui.fillRect(m.area, ui.surface_low);
        ui.frame(m.area, ui.line_col);
        m.drawDir(x, x_right, ih);
        const list_y = m.area.y + ih + 2;

        var lb: [160]u8 = undefined;
        var rb: [64]u8 = undefined;
        const current = if (m.for_ == .a) a_path else b_path;
        for (0..rows) |row| {
            const i = m.first + row;
            m.item[row] = ui.rect(m.area.x + 1, list_y + 2 + ih * @as(f32, @floatFromInt(row)), m.area.width - 2, ih);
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

        const dy = list_y + 6 + ih * @as(f32, @floatFromInt(rows));
        ui.hline(m.area.x + 4, m.area.x + m.area.width - 4, dy - 2, ui.line_soft);
        if (n == m.n_extra) {
            ui.text(x, dy + 2, ui.faint, fmt.str(&lb, "no run logs in {s}/", .{fmt.clip(m.dir.slice(), 40)}));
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

    fn startEdit(m: *Menu) void {
        m.edit = m.dir;
        m.editing = true;
        m.dir_bad = false;
    }

    fn expand(m: *const Menu, buf: []u8, path: []const u8) []const u8 {
        if (std.mem.startsWith(u8, path, "~") and m.home.len > 0) return fmt.str(buf, "{s}{s}", .{ m.home, path[1..] });
        return path;
    }

    fn applyEdit(m: *Menu, gpa: Allocator, io: Io) void {
        var buf: [512]u8 = undefined;
        var path = m.expand(&buf, m.edit.slice());
        while (path.len > 1 and path[path.len - 1] == '/') path = path[0 .. path.len - 1];
        const st = Io.Dir.cwd().statFile(io, path, .{}) catch {
            m.dir_bad = true;
            return;
        };
        if (st.kind != .directory) {
            m.dir_bad = true;
            return;
        }
        m.dir.set(path);
        m.editing = false;
        m.saveDir(io) catch |err| log.err("{s}: {t}", .{ config_path, err });
        scan(gpa, io, &m.list, m.dir.slice());
        m.hover = 0;
        m.first = 0;
    }

    fn complete(m: *Menu, io: Io) void {
        const typed = m.edit.slice();
        const slash = std.mem.lastIndexOfScalar(u8, typed, '/');
        const head = if (slash) |i| typed[0 .. i + 1] else "";
        const prefix = typed[head.len..];
        var hb: [512]u8 = undefined;
        const parent = if (head.len == 0) "." else m.expand(&hb, head);
        var dir = Io.Dir.cwd().openDir(io, parent, .{ .iterate = true }) catch return;
        defer dir.close(io);
        var common: fmt.Text(256) = .{};
        var matches: usize = 0;
        var it = dir.iterate();
        while (it.next(io) catch null) |e| {
            if (e.kind != .directory and e.kind != .sym_link) continue;
            if (std.mem.startsWith(u8, e.name, prefix) == false) continue;
            if (prefix.len == 0 and std.mem.startsWith(u8, e.name, ".")) continue;
            if (matches == 0) {
                common.set(e.name);
            } else {
                common.len = std.mem.indexOfDiff(u8, common.slice(), e.name) orelse common.len;
            }
            matches += 1;
        }
        if (matches == 0) return;
        var out: fmt.Text(512) = .{};
        out.print("{s}{s}{s}", .{ head, common.slice(), if (matches == 1) "/" else "" });
        m.edit = out;
        m.dir_bad = false;
    }

    pub fn loadDir(m: *Menu, gpa: Allocator, io: Io, home: []const u8) void {
        m.home = home;
        const data = Io.Dir.cwd().readFileAlloc(io, config_path, gpa, .limited(4096)) catch return;
        defer gpa.free(data);
        var lines = std.mem.tokenizeScalar(u8, data, '\n');
        while (lines.next()) |line| {
            const rest = std.mem.trim(u8, line, " \t\r");
            if (std.mem.startsWith(u8, rest, "runs_dir ")) m.dir.set(std.mem.trim(u8, rest["runs_dir ".len..], " \t"));
        }
    }

    fn saveDir(m: *const Menu, io: Io) !void {
        try tune.ensureDir(io, "params");
        var buf: [600]u8 = undefined;
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = config_path, .data = fmt.str(&buf, "runs_dir {s}\n", .{m.dir.slice()}) });
    }

    fn drawDir(m: *Menu, x: f32, x_right: f32, ih: f32) void {
        m.dir_row = ui.rect(m.area.x + 1, m.area.y + 2, m.area.width - 2, ih);
        if (m.editing) ui.fillRect(m.dir_row, ui.raised);
        const ty = m.dir_row.y + 3;
        ui.text(x, ty, ui.faint, "folder");
        const tx = x + ui.textWidth("folder  ");
        const hint = if (m.editing) (if (m.dir_bad) "not a folder" else "Tab complete  Enter") else "Tab / click to change";
        const hw = ui.textWidth(hint) + 8;
        const max_chars: i32 = @intFromFloat((x_right - tx - hw) / ui.char_w);
        if (m.editing) {
            const t = m.edit.slice();
            const shown = if (t.len > @as(usize, @intCast(@max(max_chars - 1, 1)))) t[t.len - @as(usize, @intCast(@max(max_chars - 1, 1)))..] else t;
            ui.text(tx, ty, ui.text_col, shown);
            ui.fillXywh(tx + ui.textWidth(shown) + 1, ty, 2, ui.line_h - 2, ui.amber);
        } else {
            ui.text(tx, ty, ui.amber, fmt.clip(m.dir.slice(), max_chars));
        }
        ui.textRight(x_right, ty, if (m.dir_bad) ui.red else ui.faint, hint);
        ui.hline(m.area.x + 4, m.area.x + m.area.width - 4, m.dir_row.y + ih + 1, ui.line_soft);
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
