const std = @import("std");
const c = @import("c");
const rl = @import("raylib");
const ui = @import("ui.zig");
const input = @import("input.zig");
const fmt = @import("fmt.zig");
const source = @import("source.zig");
const runs = @import("runs.zig");
const tune = @import("tune.zig");
const camctl = @import("camctl.zig");
const serial = @import("serial.zig");
const plots = @import("plots.zig");
const rerun_mod = @import("rerun.zig");
const export_mod = @import("export.zig");

const Io = std.Io;
const Allocator = std.mem.Allocator;
const Source = source.Source;
const log = std.log.scoped(.zview);

const live_frames = 1440;
const live_span_ms: f32 = 5000;
const sidebar_w: f32 = 480;
const label_w: f32 = 200;
const plot_h_min: f32 = 46;
const plot_h_max: f32 = 150;
const plot_gap: f32 = 4;
const timeline_h: f32 = 14;
const timeline_gap: f32 = 6;
const speeds = [_]f32{ 0.05, 0.1, 0.25, 0.5, 1.0, 2.0, 4.0 };

const Tab = enum { detect, camera, run, keys };
const n_tabs = 4;
const tab_names = [n_tabs][]const u8{ "DETECT", "CAMERA", "RUN", "KEYS" };

fn fl(x: anytype) f32 {
    return @floatFromInt(x);
}

fn isFile(io: Io, path: []const u8) bool {
    const st = Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return st.kind == .file;
}

fn isDir(io: Io, path: []const u8) bool {
    const st = Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return st.kind == .directory;
}

fn nextLogName(buf: []u8, io: Io, prefix: []const u8) []const u8 {
    var name: []const u8 = "";
    for (0..1000) |i| {
        name = fmt.str(buf, "runs/{s}_{d:0>3}.log", .{ prefix, i });
        Io.Dir.cwd().access(io, name, .{}) catch return name;
    }
    return name;
}

fn writePgm(io: Io, path: []const u8, px: []const u8, w: u16, h: u16) !void {
    const f = try Io.Dir.cwd().createFile(io, path, .{});
    defer f.close(io);
    var hb: [64]u8 = undefined;
    try f.writeStreamingAll(io, fmt.str(&hb, "P5\n{d} {d}\n255\n", .{ w, h }));
    try f.writeStreamingAll(io, px);
}

fn setTitle(s: []const u8) void {
    var buf: [600:0]u8 = undefined;
    const t = std.fmt.bufPrintSentinel(&buf, "{s}", .{s}, 0) catch return;
    rl.SetWindowTitle(t.ptr);
}

fn formatResult(buf: []u8, r: *const c.line_result_t) []const u8 {
    var ob: [24]u8 = undefined;
    var hb: [24]u8 = undefined;
    const hd = if (std.math.isNan(r.heading_deg)) "-" else fmt.signed(&hb, r.heading_deg, 1);
    return fmt.str(buf, "{s} px  {s} deg  {d:.2}", .{ fmt.signed(&ob, r.offset_px, 1), hd, r.confidence });
}

const Stats = struct {
    on: bool = false,
    t0: f64 = 0,
    n: usize = 0,
    build: f64 = 0,
    present: f64 = 0,
    max_build: f64 = 0,
    max_present: f64 = 0,

    fn add(s: *Stats, io: Io, build: f64, present: f64) void {
        if (s.on == false) return;
        s.n += 1;
        s.build += build;
        s.present += present;
        s.max_build = @max(s.max_build, build);
        s.max_present = @max(s.max_present, present);
        const now = rl.GetTime();
        if (now - s.t0 < 2.0) return;
        const el = now - s.t0;
        const n: f64 = @floatFromInt(s.n);
        var buf: [160]u8 = undefined;
        const line = fmt.str(&buf, "{d:5.1} fps  build avg {d:5.2} max {d:5.2} ms  present avg {d:5.2} max {d:5.2} ms\n", .{
            n / el, s.build * 1e3 / n, s.max_build * 1e3, s.present * 1e3 / n, s.max_present * 1e3,
        });
        Io.File.stdout().writeStreamingAll(io, line) catch {};
        s.* = .{ .on = true, .t0 = now };
    }
};

const Keep = struct {
    live_port: []const u8 = "/dev/ttyACM0",
    detect_on: bool = true,
    tab: Tab = .detect,
    menu: runs.Menu = .{},
    b_open: bool = false,
    b_path: fmt.Text(512) = .{},
    b_csv: fmt.Text(530) = .{},
    b: Source = .{},
    b_shift: f32 = 0,
    b_gen: u32 = 0,
    b_image: ui.Image = .{},
    b_shown_seq: ?u32 = null,
    b_shown_none: bool = false,

    fn bLoad(k: *Keep, gpa: Allocator, io: Io, path: []const u8) void {
        if (k.b_open) k.b.deinit(gpa, io);
        k.b_open = false;
        k.b_path = .{};
        k.b_shift = 0;
        k.b_shown_seq = null;
        k.b_gen +%= 1;
        if (path.len == 0) return;
        k.b_path.set(path);
        k.b = Source.openLog(gpa, io, k.b_path.slice()) catch |err| {
            log.err("{s}: {t}", .{ path, err });
            k.b = .{};
            k.b_path = .{};
            return;
        };
        k.b_csv.print("{s}.csv", .{fmt.stem(path)});
        if (isFile(io, k.b_csv.slice())) k.b.attachCsv(gpa, io, k.b_csv.slice()) catch |err| log.err("{s}: {t}", .{ k.b_csv.slice(), err });
        k.b_open = true;
    }

    fn deinit(k: *Keep, gpa: Allocator, io: Io) void {
        k.bLoad(gpa, io, "");
        k.b_image.destroy();
        k.menu.deinit(gpa);
    }

    fn bIndexAt(k: *const Keep, t_a: f32) ?usize {
        if (k.b_open == false) return null;
        const n = k.b.count();
        const t = t_a - k.b_shift;
        if (n == 0 or t < k.b.tMs(0) - 1 or t > k.b.tMs(n - 1) + 1) return null;
        return k.b.indexAt(t);
    }
};

fn matchSeries(se: *const plots.Series, list: []const plots.Series) ?usize {
    if (se.kind == .pc) return null;
    for (list, 0..) |*l, k| {
        if (l.kind != se.kind) continue;
        if (if (se.kind == .fixed) l.index == se.index else std.mem.eql(u8, l.nameStr(), se.nameStr())) return k;
    }
    return null;
}

const App = struct {
    gpa: Allocator,
    io: Io,
    stats_on: bool,
};

const Result = enum { quit, next, failed };

const Layout = struct {
    ow: f32 = 0,
    oh: f32 = 0,
    sb_x: f32 = 0,
    img_hh: f32 = 0,
    split: bool = false,
    img_area: ui.Rect = std.mem.zeroes(ui.Rect),
    plots_y: f32 = 0,
    plot_h: f32 = 0,
    shown: usize = 0,
};

const Column = struct {
    x: f32,
    xr: f32,
    y: f32,
    bottom: f32,
    max_chars: i32,

    fn row(col: *Column, label: []const u8, vc: ui.Color, value: []const u8) void {
        ui.rowKv(col.x, col.xr, col.y, label, vc, value);
        col.y += ui.line_h;
    }

    fn line(col: *Column, tc: ui.Color, s: []const u8) void {
        ui.text(col.x, col.y, tc, s);
        col.y += ui.line_h;
    }

    fn heading(col: *Column, t: []const u8) void {
        col.y = ui.heading(col.x, col.xr, col.y, t);
    }
};

const Session = struct {
    app: *const App,
    keep: *Keep,
    arg: []const u8,
    result: Result = .quit,
    quit: bool = false,
    next_path: fmt.Text(512) = .{},
    win_title: fmt.Text(600) = .{},

    src: Source = .{},
    tn: tune.Tune = undefined,
    n_algos: usize = 0,
    robot_algo: ?usize = null,
    robot_params: *const c.line_params_t = &c.line_params_default,

    shared: serial.Shared = undefined,
    thread: ?std.Thread = null,
    incoming: serial.Frame = .{},
    status: fmt.Text(128) = .{},
    cam: camctl.Cam = .{},
    cam_err: fmt.Text(96) = .{},
    frames_this_second: u32 = 0,
    fps: f32 = 0,
    fps_t0: f64 = 0,
    last_us: u32 = 0,

    image: ui.Image = .{},
    px: ?[]const u8 = null,
    series: [plots.max_series]plots.Series = undefined,
    n_series: usize = 0,
    n_csv_series: usize = 0,
    b_series: [plots.max_series]plots.Series = undefined,
    n_b_series: usize = 0,
    b_gen_seen: ?u32 = null,
    b_match: [plots.max_series]?usize = @splat(null),

    cur_seq: u32 = 0,
    shown_seq: ?u32 = null,
    paused: bool = true,
    play_t: f32 = 0,
    speed_i: usize = 4,
    view0: f32 = 0,
    view1: f32 = 1,
    view_set: bool = false,
    plot_first: usize = 0,
    scrubbing: bool = false,
    last_tick: f64 = 0,

    algo_sel: usize = 0,
    menu: tune.AlgoMenu = undefined,
    det: [tune.max_algos]ui.Detection = @splat(.{}),
    det_dirty: bool = true,
    sharp: f32 = 0,
    best: f32 = 0,
    histo: plots.Histo = .{},
    rr: rerun_mod.Rerun = .{},
    exp: ?export_mod.Export = null,

    timeline: ui.Rect = std.mem.zeroes(ui.Rect),
    plots_r: ui.Rect = std.mem.zeroes(ui.Rect),
    labels: ui.Rect = std.mem.zeroes(ui.Rect),
    tab_rect: [n_tabs]ui.Rect = @splat(std.mem.zeroes(ui.Rect)),
    frame_rect: export_mod.IRect = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    lay: Layout = .{},

    n: usize = 0,
    idx: usize = 0,
    new_idx: i64 = 0,
    jumped: bool = false,
    single: bool = true,
    cur: ?*const c.line_params_t = null,
    b_on: bool = false,
    b_idx: ?usize = null,
    b_px: bool = false,
    b_det: ?ui.Detection = null,
    b_det_dirty: bool = true,
    b_res: c.line_result_t = std.mem.zeroes(c.line_result_t),
    b_dbg: c.line_debug_t = std.mem.zeroes(c.line_debug_t),
    rec: ?*const source.Record = null,
    robot_res: c.line_result_t = std.mem.zeroes(c.line_result_t),
    robot_dbg: c.line_debug_t = std.mem.zeroes(c.line_debug_t),

    q: input.Queue = .{},
    stats: Stats = .{},
    lb: [300]u8 = undefined,
    val: [32]u8 = undefined,

    fn open(self: *Session, app: *const App, keep: *Keep, arg: []const u8, csv_arg: ?[]const u8) !void {
        const gpa = app.gpa;
        const io = app.io;
        const kind: source.Kind = if (isFile(io, arg) == false)
            .live
        else if (std.ascii.endsWithIgnoreCase(arg, ".csv"))
            .csv
        else
            .log;
        const live = kind == .live;
        self.* = .{
            .app = app,
            .keep = keep,
            .arg = arg,
            .paused = live == false,
            .view1 = if (live) live_span_ms else 1,
            .view_set = live,
            .shared = .{ .port = arg },
            .src = switch (kind) {
                .live => .initLive(live_frames, &.{"sharpness"}),
                .csv => try .openCsv(gpa, io, arg),
                .log => try .openLog(gpa, io, arg),
            },
        };
        errdefer self.src.deinit(gpa, io);

        if (self.src.kind == .log) {
            var csv_buf: [512]u8 = undefined;
            const cp = if (csv_arg) |a| fmt.str(&csv_buf, "{s}", .{a}) else fmt.str(&csv_buf, "{s}.csv", .{fmt.stem(arg)});
            if (isFile(io, cp)) {
                self.src.attachCsv(gpa, io, cp) catch |err| log.err("{s}: {t}", .{ cp, err });
            } else if (csv_arg != null) {
                log.warn("{s}: not found", .{cp});
            }
        }

        self.tn = tune.Tune.init(gpa, io);
        self.n_algos = self.tn.n_algos;
        if (self.n_algos == 0) {
            return error.NoAlgorithms;
        }
        self.menu = .{ .n_algos = self.n_algos, .extra = "all (compare)" };
        if (live == false) {
            for (0..self.n_algos) |a| {
                if (std.mem.eql(u8, tune.algoName(a), source.cstr(&self.src.hdr.algo))) self.robot_algo = a;
            }
            if (self.src.hdr.params_bytes == @sizeOf(c.line_params_t)) {
                self.robot_params = &self.src.hdr.params;
                if (self.robot_algo) |ra| self.tn.paramsOf(ra).* = self.src.hdr.params;
            }
        }
        self.algo_sel = self.robot_algo orelse 0;

        self.n_series = plots.makeSeries(&self.src, &self.series);
        for (self.series[0..self.n_series]) |s| {
            if (s.kind == .csv) self.n_csv_series += 1;
        }

        self.win_title.print("zview - {s}", .{arg});
        setTitle(self.win_title.slice());
        keep.b_shown_seq = null;

        if (live) {
            self.thread = try std.Thread.spawn(.{}, serial.thread, .{ &self.shared, gpa, io });
        }
        const now = rl.GetTime();
        self.last_tick = now;
        self.fps_t0 = now;
        self.stats = .{ .on = app.stats_on, .t0 = now };
    }

    fn close(self: *Session) void {
        const gpa = self.app.gpa;
        const io = self.app.io;
        if (self.thread) |t| {
            self.shared.running.store(false, .release);
            t.join();
        }
        self.shared.latest.deinit(gpa);
        self.incoming.deinit(gpa);
        self.stopExport(.cancelled);
        self.rr.deinit(gpa);
        self.image.destroy();
        self.src.deinit(gpa, io);
    }

    fn run(self: *Session) Result {
        while (true) {
            const frame_t0 = rl.GetTime();
            self.beginFrame();
            self.handleEvents();
            if (self.quit) break;
            self.update() catch |err| {
                log.err("{t}", .{err});
                break;
            };
            self.layout();
            rl.BeginDrawing();
            rl.ClearBackground(ui.desk);
            self.draw();
            self.exportFrame();
            const frame_t1 = rl.GetTime();
            rl.EndDrawing();
            self.stats.add(self.app.io, frame_t1 - frame_t0, rl.GetTime() - frame_t1);
        }
        return self.result;
    }

    fn selectAlgo(self: *Session) void {
        self.single = self.algo_sel < self.n_algos;
        self.tn.select(if (self.single) self.algo_sel else null);
        self.cur = if (self.single) self.tn.paramsOf(self.algo_sel) else null;
    }

    fn beginFrame(self: *Session) void {
        self.selectAlgo();
        self.n = self.src.count();
        self.idx = self.src.findSeq(self.cur_seq);
        self.new_idx = @intCast(self.idx);
        self.jumped = false;
    }

    fn jump(self: *Session, i: i64) void {
        self.new_idx = i;
        self.jumped = true;
    }

    fn sourceName(self: *const Session) []const u8 {
        return if (self.src.kind == .live) "live" else fmt.baseName(self.src.path);
    }

    fn aPath(self: *const Session) []const u8 {
        return if (self.src.kind == .live) "" else self.src.path;
    }

    fn handleEvents(self: *Session) void {
        const gpa = self.app.gpa;
        const io = self.app.io;
        const keep = self.keep;
        input.poll(&self.q);
        for (self.q.events()) |e| {
            if (e == .quit) self.quit = true;
            var picked: ?runs.Picked = null;
            if (keep.menu.event(gpa, io, e, self.src.kind == .log, self.aPath(), keep.b_path.slice(), &picked)) {
                self.menu.open = false;
                if (picked) |p| self.pick(p);
                continue;
            }
            const before = self.algo_sel;
            if (self.menu.event(e, &self.algo_sel)) {
                if (self.algo_sel != before) self.det_dirty = true;
                continue;
            }
            if (e == .down and e.down.button == .left) {
                if (self.tabAt(e.down.x, e.down.y)) |t| {
                    keep.tab = t;
                    continue;
                }
            }
            if (self.src.kind == .live and keep.tab == .camera and self.cam.event(e, true)) continue;
            if (keep.tab == .detect and self.tn.event(e, true)) {
                self.det_dirty = true;
                continue;
            }
            switch (e) {
                .down => |b| {
                    if (b.button == .left and self.n > 0 and self.exp == null and
                        (ui.inRect(self.timeline, b.x, b.y) or ui.inRect(self.plots_r, b.x, b.y))) self.scrubbing = true;
                },
                .up => |b| {
                    if (b.button == .left) self.scrubbing = false;
                },
                .wheel => |w| self.onWheel(w),
                .char => |ch| {
                    if (ch == '[' and self.speed_i > 0) self.speed_i -= 1;
                    if (ch == ']' and self.speed_i < speeds.len - 1) self.speed_i += 1;
                },
                .key => |k| self.onKey(k.key, k.shift),
                else => {},
            }
        }
    }

    fn pick(self: *Session, p: runs.Picked) void {
        if (p.for_ == .b) self.keep.bLoad(self.app.gpa, self.app.io, p.path);
        if (p.for_ != .a) return;
        const other = if (self.src.kind == .live) p.path.len > 0 else std.mem.eql(u8, p.path, self.src.path) == false;
        if (other == false) return;
        self.next_path.set(p.path);
        self.result = .next;
        self.quit = true;
    }

    fn tabAt(self: *const Session, x: f32, y: f32) ?Tab {
        for (self.tab_rect, 0..) |r, t| {
            if (ui.inRect(r, x, y)) return @fromBackingInt(@intCast(t));
        }
        return null;
    }

    fn onWheel(self: *Session, w: f32) void {
        const m = ui.mouse();
        if (ui.inRect(self.labels, m.x, m.y)) {
            if (w < 0) self.plot_first += 1 else self.plot_first -|= 1;
            return;
        }
        if (ui.inRect(self.plots_r, m.x, m.y) == false or self.n < 2) return;
        const t_lo = self.src.tMs(0);
        const t_hi = self.src.tMs(self.n - 1);
        const f: f32 = if (w > 0) 0.8 else 1.25;
        var a: f32 = undefined;
        var b: f32 = undefined;
        const following = self.src.kind == .live and self.paused == false;
        if (following) {
            b = self.view1;
            a = b - (self.view1 - self.view0) * f;
        } else {
            const tm = self.view0 + (self.view1 - self.view0) * (m.x - self.plots_r.x) / self.plots_r.width;
            a = tm - (tm - self.view0) * f;
            b = tm + (self.view1 - tm) * f;
        }
        if (b - a < 20) {
            const cc = (a + b) / 2;
            a = cc - 10;
            b = cc + 10;
        }
        if (b - a > t_hi - t_lo and self.src.kind != .live) {
            a = t_lo;
            b = t_hi;
        }
        if (a < t_lo and following == false) {
            b += t_lo - a;
            a = t_lo;
        }
        if (b > t_hi and following == false) {
            a -= b - t_hi;
            b = t_hi;
        }
        self.view0 = a;
        self.view1 = b;
    }

    fn onKey(self: *Session, k: c_int, shift: bool) void {
        const gpa = self.app.gpa;
        const io = self.app.io;
        const keep = self.keep;
        const n = self.n;
        const idx: i64 = @intCast(self.idx);
        const step: i64 = if (shift) 10 else 1;
        if (self.exp != null) {
            if (k == rl.KEY_ESCAPE or k == rl.KEY_Q) self.stopExport(.cancelled);
            return;
        }
        switch (k) {
            rl.KEY_ESCAPE, rl.KEY_Q => self.quit = true,
            rl.KEY_V => self.startExport(shift),
            rl.KEY_SPACE => self.togglePlay(),
            rl.KEY_RIGHT => self.jump(idx + step),
            rl.KEY_LEFT => self.jump(idx - step),
            rl.KEY_HOME => self.jump(0),
            rl.KEY_END => self.jump(@as(i64, @intCast(n)) - 1),
            rl.KEY_COMMA => self.speed_i -|= 1,
            rl.KEY_PERIOD => self.speed_i = @min(self.speed_i + 1, speeds.len - 1),
            rl.KEY_A => {
                const steps = self.n_algos + 1;
                self.algo_sel = (self.algo_sel + (if (shift) steps - 1 else 1)) % steps;
                self.det_dirty = true;
            },
            rl.KEY_D => {
                keep.detect_on = keep.detect_on == false;
                self.det_dirty = true;
            },
            rl.KEY_T => keep.tab = .detect,
            rl.KEY_F, rl.KEY_H, rl.KEY_C => keep.tab = .camera,
            rl.KEY_TAB => keep.tab = @fromBackingInt(@intCast((@backingInt(keep.tab) + (if (shift) @as(usize, n_tabs - 1) else 1)) % n_tabs)),
            rl.KEY_ONE...rl.KEY_ONE + n_tabs - 1 => keep.tab = @fromBackingInt(@intCast(@as(usize, @intCast(k - rl.KEY_ONE)))),
            rl.KEY_O => {
                self.menu.open = false;
                keep.menu.openFor(gpa, io, .a, self.aPath());
            },
            rl.KEY_B => if (self.src.kind == .log) {
                self.menu.open = false;
                keep.menu.openFor(gpa, io, .b, keep.b_path.slice());
            },
            rl.KEY_J, rl.KEY_K => if (keep.b_open and self.src.kind == .log) {
                keep.b_shift += (if (k == rl.KEY_K) @as(f32, 1) else -1) * (if (shift) @as(f32, 100) else 10);
                keep.b_shown_seq = null;
            },
            rl.KEY_E => self.nextDisagreement(shift),
            rl.KEY_R => self.best = self.sharp,
            rl.KEY_P => {
                if (self.src.kind == .live and keep.tab == .camera) {
                    self.cam.save(io) catch |err| log.err("camera save: {t}", .{err});
                } else {
                    self.tn.save(io) catch |err| log.err("params save: {t}", .{err});
                }
            },
            rl.KEY_Z => if (n > 1) {
                self.view0 = self.src.tMs(0);
                self.view1 = self.src.tMs(n - 1);
                if (self.src.kind == .live and self.paused == false) self.view0 = self.view1 - @max(self.view1 - self.view0, live_span_ms);
            },
            rl.KEY_S => self.saveFrame(),
            rl.KEY_W => self.saveWindow(),
            else => {},
        }
    }

    fn togglePlay(self: *Session) void {
        if (self.src.kind == .live) {
            self.paused = self.paused == false;
            return;
        }
        if (self.n == 0) return;
        if (self.paused and self.idx + 1 == self.n) self.new_idx = 0;
        self.paused = self.paused == false;
        self.play_t = self.src.tMs(@intCast(std.math.clamp(self.new_idx, 0, @as(i64, @intCast(self.n)) - 1)));
    }

    fn nextDisagreement(self: *Session, back: bool) void {
        const n = self.n;
        if (self.rr.algo == null or n == 0) return;
        const dir: usize = if (back) n - 1 else 1;
        for (1..n) |j| {
            const i = (self.idx + dir * j) % n;
            if (self.rr.disagrees(&self.src, i)) return self.jump(@intCast(i));
        }
    }

    fn viewRange(self: *const Session) struct { usize, usize } {
        const a = self.src.indexAt(self.view0);
        return .{ a, @max(a, self.src.indexAt(self.view1)) };
    }

    fn startExport(self: *Session, whole_window: bool) void {
        if (self.n == 0 or self.src.kind == .csv) return;
        const a, const b = self.viewRange();
        const span = self.src.tMs(b) - self.src.tMs(a);
        const efps: f32 = if (b > a and span > 0) fl(b - a) * 1000 / span else 20;
        const whole: export_mod.IRect = .{ .x = 0, .y = 0, .w = rl.GetRenderWidth(), .h = rl.GetRenderHeight() };
        var rc = whole;
        if (whole_window == false) {
            const fr = self.frame_rect;
            const x0 = @max(fr.x, 0);
            const y0 = @max(fr.y, 0);
            const x1 = @min(fr.x + fr.w, whole.w);
            const y1 = @min(fr.y + fr.h, whole.h);
            if (x1 > x0 and y1 > y0) rc = .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
        }
        self.exp = export_mod.Export.start(self.app.gpa, self.app.io, self.sourceName(), a, b, rc, efps) catch |err| return log.err("export: {t}", .{err});
        self.paused = true;
        self.scrubbing = false;
    }

    fn saveFrame(self: *Session) void {
        const io = self.app.io;
        const p = self.px orelse return;
        var nb: [160]u8 = undefined;
        const dir = if (isDir(io, "images/real")) "images/real/" else "";
        const name = fmt.str(&nb, "{s}{s}_{d:0>5}.pgm", .{ dir, self.sourceName(), self.cur_seq });
        if (writePgm(io, name, p, self.src.hdr.width, self.src.hdr.height)) {
            log.info("saved {s}", .{name});
        } else |err| log.err("{s}: {t}", .{ name, err });
    }

    fn saveWindow(self: *Session) void {
        const gpa = self.app.gpa;
        const io = self.app.io;
        if (self.n == 0 or self.src.kind == .csv) return;
        tune.ensureDir(io, "runs") catch |err| return log.err("runs/: {t}", .{err});
        const a, const b = self.viewRange();
        const base = self.sourceName();
        var nb: [160]u8 = undefined;
        const name = nextLogName(&nb, io, base);
        var note_b: [64]u8 = undefined;
        const opts: source.SaveOptions = switch (self.src.kind) {
            .live => .{
                .algo = if (self.single) tune.algoName(self.algo_sel) else "",
                .params = if (self.single) self.cur else &c.line_params_default,
                .note = "recorded live by zview",
            },
            else => .{ .note = fmt.str(&note_b, "cut from {s}", .{base}) },
        };
        self.src.save(gpa, io, name, a, b, opts) catch |err| return log.err("{s}: {t}", .{ name, err });
        log.info("saved {s} ({d} frames)", .{ name, b - a + 1 });
    }

    fn update(self: *Session) !void {
        self.syncB();
        self.selectAlgo();
        if (self.src.kind == .live) try self.intake();
        self.movePosition();
        try self.loadFrame();
        self.redetect();
        if (self.src.kind == .log) {
            const on = self.keep.detect_on and self.single and self.src.hdr.pixel_bytes > 0;
            self.rr.set(self.app.gpa, &self.src, if (on) self.algo_sel else null, self.cur);
            self.rr.step(self.app.io, &self.src, 0.004);
        }
        try self.loadB();
        self.redetectB();
        self.rec = if (self.n > 0) self.src.recAt(self.idx) else null;
        self.robot_res = std.mem.zeroes(c.line_result_t);
        self.robot_dbg = std.mem.zeroes(c.line_debug_t);
        if (self.src.kind != .live) {
            if (self.rec) |r| c.runlog_get_detection(r, &self.robot_res, &self.robot_dbg);
        }
    }

    fn syncB(self: *Session) void {
        const keep = self.keep;
        if (keep.b_gen == self.b_gen_seen) return;
        self.b_gen_seen = keep.b_gen;
        self.n_b_series = if (keep.b_open) plots.makeSeries(&keep.b, &self.b_series) else 0;
        for (0..self.n_series) |k| self.b_match[k] = matchSeries(&self.series[k], self.b_series[0..self.n_b_series]);
        keep.b_shown_seq = null;
    }

    fn intake(self: *Session) !void {
        const io = self.app.io;
        const sh = &self.shared;
        var got = false;
        sh.lock.lockUncancelable(io);
        if (sh.fresh) {
            std.mem.swap(serial.Frame, &self.incoming, &sh.latest);
            sh.fresh = false;
            got = true;
        }
        self.status = sh.status;
        sh.cam_on = self.keep.tab == .camera;
        for (self.cam.ops[0..self.cam.n_ops]) |o| {
            var j: usize = 0;
            while (j < sh.n_cam_ops and sh.cam_ops[j].reg != o.reg) j += 1;
            if (j < camctl.max_ops) {
                sh.cam_ops[j] = o;
                if (j == sh.n_cam_ops) sh.n_cam_ops += 1;
            }
            sh.cam_reg[o.reg] = o.val;
        }
        self.cam.n_ops = 0;
        self.cam.reg = sh.cam_reg;
        self.cam.have = sh.cam_have;
        self.cam_err = sh.cam_err;
        sh.lock.unlock(io);

        if (got) try self.record();
        const now = rl.GetTime();
        if (now - self.fps_t0 >= 1.0) {
            self.fps = @floatCast(@as(f64, @floatFromInt(self.frames_this_second)) / (now - self.fps_t0));
            self.frames_this_second = 0;
            self.fps_t0 = now;
        }
    }

    fn record(self: *Session) !void {
        self.frames_this_second += 1;
        const now_us: u32 = @truncate(@as(u64, @intFromFloat(rl.GetTime() * 1e6)));
        defer self.last_us = now_us;
        if (self.paused) return;
        const f = &self.incoming;
        var rec = std.mem.zeroes(source.Record);
        rec.t_us = now_us;
        rec.frame_no = self.src.next_seq;
        rec.loop_us = if (self.last_us != 0) now_us -% self.last_us else 0;
        rec.flags = source.f_pixels;
        const pix = f.pixels[0 .. @as(usize, f.w) * f.h];
        if (self.keep.detect_on and self.single) {
            var d: ui.Detection = .{};
            ui.runDetection(self.algo_sel, pix, f.w, f.h, self.cur.?, &d);
            c.runlog_set_detection(&rec, &d.res, &d.dbg);
            rec.detect_us = @intFromFloat(d.us);
        }
        rec.channel[0] = plots.sharpness(pix, f.w, f.h);
        try self.src.push(self.app.gpa, pix, f.w, f.h, rec);
        self.n = self.src.count();
        self.new_idx = @as(i64, @intCast(self.n)) - 1;
    }

    fn movePosition(self: *Session) void {
        const n = self.n;
        if (self.scrubbing and n > 0) {
            const m = ui.mouse();
            const tl = self.timeline;
            const lo, const hi = self.timeAxis();
            const t = if (m.y < tl.y + tl.height + 2)
                lo + (hi - lo) * (m.x - tl.x) / tl.width
            else
                self.view0 + (self.view1 - self.view0) * (m.x - self.plots_r.x) / self.plots_r.width;
            self.jump(@intCast(self.src.indexAt(t)));
        }
        if (self.jumped) self.paused = true;

        const now = rl.GetTime();
        if (self.src.kind != .live and self.paused == false and n > 0) {
            self.play_t += @as(f32, @floatCast((now - self.last_tick) * 1000)) * speeds[self.speed_i];
            self.new_idx = @intCast(self.src.indexAt(self.play_t));
            if (self.play_t >= self.src.tMs(n - 1)) {
                self.paused = true;
                self.new_idx = @as(i64, @intCast(n)) - 1;
            }
        }
        self.last_tick = now;

        if (n > 0) {
            self.idx = @intCast(std.math.clamp(self.new_idx, 0, @as(i64, @intCast(n)) - 1));
            self.cur_seq = self.src.seq(self.idx);
            self.followView();
        }
        if (self.exp != null and n > 0) {
            self.paused = true;
            self.idx = @min(self.exp.?.cur, n - 1);
            self.cur_seq = self.src.seq(self.idx);
        }
    }

    fn followView(self: *Session) void {
        const t_lo = self.src.tMs(0);
        const t_hi = self.src.tMs(self.n - 1);
        if (self.view_set == false) {
            self.view0 = t_lo;
            self.view1 = if (t_hi > t_lo) t_hi else t_lo + 1;
            self.view_set = true;
        }
        const span = self.view1 - self.view0;
        const tc = self.src.tMs(self.idx);
        if (self.src.kind == .live and self.paused == false) {
            self.view1 = t_hi;
            self.view0 = t_hi - span;
        } else if (tc < self.view0 or tc > self.view1) {
            self.view0 = tc - (if (tc > self.view1) @as(f32, 0.9) else 0.1) * span;
            if (self.view0 + span > t_hi) self.view0 = t_hi - span;
            if (self.view0 < t_lo) self.view0 = t_lo;
            self.view1 = self.view0 + span;
        }
    }

    fn loadFrame(self: *Session) !void {
        if (self.n == 0 or self.cur_seq == self.shown_seq) return;
        self.px = self.src.pixels(self.app.io, self.idx);
        if (self.px) |p| {
            try self.image.update(p, self.src.hdr.width, self.src.hdr.height);
            self.sharp = plots.sharpness(p, self.src.hdr.width, self.src.hdr.height);
            self.histo.make(p);
            if (self.sharp > self.best) self.best = self.sharp;
        }
        self.shown_seq = self.cur_seq;
        self.det_dirty = true;
    }

    fn redetect(self: *Session) void {
        if (self.det_dirty == false) return;
        self.det_dirty = false;
        self.b_det_dirty = true;
        self.det = @splat(.{});
        if (self.keep.detect_on == false) return;
        const p = self.px orelse return;
        for (0..self.n_algos) |a| {
            if (self.single == false or a == self.algo_sel)
                ui.runDetection(a, p, self.src.hdr.width, self.src.hdr.height, self.tn.paramsOf(a), &self.det[a]);
        }
    }

    fn loadB(self: *Session) !void {
        const keep = self.keep;
        self.b_on = self.src.kind == .log and keep.b_open;
        self.b_idx = if (self.b_on and self.n > 0) keep.bIndexAt(self.src.tMs(self.idx)) else null;
        self.b_px = false;
        self.b_res = std.mem.zeroes(c.line_result_t);
        self.b_dbg = std.mem.zeroes(c.line_debug_t);
        const bi = self.b_idx orelse return;
        const bseq = keep.b.seq(bi);
        if (keep.b_shown_seq != bseq) {
            if (keep.b.pixels(self.app.io, bi)) |p| {
                try keep.b_image.update(p, keep.b.hdr.width, keep.b.hdr.height);
                keep.b_shown_none = false;
            } else {
                keep.b_shown_none = true;
            }
            keep.b_shown_seq = bseq;
            self.b_det_dirty = true;
        }
        self.b_px = keep.b_shown_none == false and keep.b_image.tex.id != 0;
        c.runlog_get_detection(keep.b.recAt(bi), &self.b_res, &self.b_dbg);
    }

    fn redetectB(self: *Session) void {
        const keep = self.keep;
        const usable = self.b_px and keep.detect_on and self.single;
        if (usable == false) {
            self.b_det = null;
            return;
        }
        if (self.b_det_dirty == false and self.b_det != null) return;
        self.b_det_dirty = false;
        const p = keep.b.pixels(self.app.io, self.b_idx.?) orelse {
            self.b_det = null;
            return;
        };
        var d: ui.Detection = .{};
        ui.runDetection(self.algo_sel, p, keep.b.hdr.width, keep.b.hdr.height, self.cur.?, &d);
        self.b_det = d;
    }

    fn layout(self: *Session) void {
        var l: Layout = .{};
        l.ow = fl(rl.GetRenderWidth());
        l.oh = fl(rl.GetRenderHeight());
        l.sb_x = l.ow - sidebar_w;
        l.img_hh = if (self.src.kind == .csv) 0 else @max(160, l.oh * 0.52);
        l.split = self.b_on and self.keep.b.hdr.pixel_bytes > 0;
        l.img_area = ui.rect(0, 0, if (l.split) l.sb_x / 2 else l.sb_x, l.img_hh);
        const rows_h = if (self.b_on) 2 * timeline_h + timeline_gap else timeline_h;
        self.timeline = ui.rect(ui.pad + label_w, l.img_hh + 10, l.sb_x - 2 * ui.pad - label_w, rows_h);
        l.plots_y = self.timeline.y + self.timeline.height + 10;
        const plots_h = l.oh - l.plots_y - ui.line_h - 8;
        const rows: usize = @intFromFloat(@max(1, @floor((plots_h + plot_gap) / (plot_h_min + plot_gap))));
        const ns = self.n_series;
        l.plot_h = if (ns > 0 and ns <= rows) @min(plot_h_max, (plots_h + plot_gap) / fl(ns) - plot_gap) else plot_h_min;
        if (self.plot_first + rows > ns) self.plot_first = if (ns > rows) ns - rows else 0;
        l.shown = @min(rows, ns - self.plot_first);
        self.plots_r = ui.rect(self.timeline.x, l.plots_y, self.timeline.width, fl(l.shown) * (l.plot_h + plot_gap));
        self.labels = ui.rect(ui.pad, l.plots_y, label_w, self.plots_r.height);
        self.lay = l;
    }

    fn draw(self: *Session) void {
        self.drawImages();
        self.drawTimeline();
        if (self.n > 0) self.drawPlots();
        self.drawSidebar();
        self.menu.drawList(self.lay.sb_x + ui.pad, self.lay.ow - ui.pad, self.algo_sel);
        self.keep.menu.drawList(self.app.io, self.lay.sb_x + ui.pad, self.lay.ow - ui.pad, self.lay.oh - ui.pad, self.aPath(), self.keep.b_path.slice(), self.keep.live_port);
    }

    fn drawImages(self: *Session) void {
        const l = &self.lay;
        var shot: ?ui.Rect = null;
        if (self.px != null and self.image.tex.id != 0) {
            const dst = self.drawA();
            shot = dst;
        } else if (self.src.kind != .csv) {
            ui.text(ui.pad + 8, ui.pad + 8, ui.faint, if (self.n == 0) "no image yet" else "no pixels logged for this frame");
        }
        if (l.split) {
            const dst = self.drawB();
            if (shot) |s| {
                const x0 = @min(s.x, dst.x);
                const y0 = @min(s.y, dst.y);
                shot = ui.rect(x0, y0, @max(s.x + s.width, dst.x + dst.width) - x0, @max(s.y + s.height, dst.y + dst.height) - y0);
            } else shot = dst;
        }
        self.frame_rect = if (shot) |s|
            .{ .x = @as(i32, @intFromFloat(s.x)) - 4, .y = @as(i32, @intFromFloat(s.y)) - 4, .w = @as(i32, @intFromFloat(s.width)) + 8, .h = @as(i32, @intFromFloat(s.height)) + 8 }
        else
            .{ .x = 0, .y = 0, .w = @intFromFloat(l.sb_x), .h = @intFromFloat(l.img_hh) };
    }

    fn badge(dst: ui.Rect, tc: ui.Color, s: []const u8) void {
        ui.fillXywh(dst.x, dst.y, ui.textWidth(s) + 12, ui.line_h + 4, ui.surface);
        ui.text(dst.x + 6, dst.y + 2, tc, s);
    }

    fn drawA(self: *Session) ui.Rect {
        const w: i32 = self.src.hdr.width;
        const h: i32 = self.src.hdr.height;
        const area = self.lay.img_area;
        const dst = ui.fitRect(w, h, ui.rect(area.x + 8, area.y + 8, area.width - 16, area.height - 8));
        self.image.draw(dst);
        ui.frame(ui.rect(dst.x - 1, dst.y - 1, dst.width + 2, dst.height + 2), ui.line_col);
        ui.drawRefRow(dst, w, h, self.cur orelse self.robot_params);
        if (self.src.kind != .live) ui.drawDetection(dst, w, h, self.robot_params, &self.robot_res, &self.robot_dbg, ui.robot, true);
        if (self.keep.detect_on) {
            if (self.single) {
                const d = &self.det[self.algo_sel];
                ui.drawDetection(dst, w, h, self.cur.?, &d.res, &d.dbg, ui.algoColor(self.algo_sel), self.src.kind == .live);
            } else {
                for (0..self.n_algos) |a| ui.drawDetection(dst, w, h, self.tn.paramsOf(a), &self.det[a].res, &self.det[a].dbg, ui.algoColor(a), false);
            }
        }
        if (self.exp != null) {
            var sb: [128]u8 = undefined;
            const stamp = fmt.str(&sb, "{s}  {d:.3} s  #{d}", .{ self.sourceName(), self.src.tMs(self.idx) / 1000, self.idx + 1 });
            const sw = ui.textWidth(stamp) + 12;
            ui.fillXywh(dst.x, dst.y + dst.height - ui.line_h - 4, sw, ui.line_h + 4, ui.surface);
            ui.text(dst.x + 6, dst.y + dst.height - ui.line_h - 2, ui.text_col, stamp);
        }
        if (self.lay.split) badge(dst, ui.text_col, "A");
        return dst;
    }

    fn drawB(self: *Session) ui.Rect {
        const keep = self.keep;
        const bh = &keep.b.hdr;
        const area = self.lay.img_area;
        const b_area = ui.rect(area.width, 0, area.width, self.lay.img_hh);
        const dst = ui.fitRect(bh.width, bh.height, ui.rect(b_area.x + 8, b_area.y + 8, b_area.width - 16, b_area.height - 8));
        if (self.b_px) {
            keep.b_image.draw(dst);
            const bp: *const c.line_params_t = if (bh.params_bytes == @sizeOf(c.line_params_t)) &bh.params else &c.line_params_default;
            ui.drawRefRow(dst, bh.width, bh.height, bp);
            ui.drawDetection(dst, bh.width, bh.height, bp, &self.b_res, &self.b_dbg, ui.robot, true);
            if (self.b_det) |*d| ui.drawDetection(dst, bh.width, bh.height, self.cur.?, &d.res, &d.dbg, ui.algoColor(self.algo_sel), false);
        } else {
            ui.fillRect(dst, ui.surface_low);
            ui.text(dst.x + 8, dst.y + ui.line_h + 12, ui.faint, if (self.b_idx == null) "B has no frame at this time" else "no pixels logged for this frame");
        }
        ui.frame(ui.rect(dst.x - 1, dst.y - 1, dst.width + 2, dst.height + 2), ui.b_color);
        badge(dst, ui.b_color, "B");
        return dst;
    }

    fn timeAxis(self: *const Session) struct { f32, f32 } {
        if (self.n == 0) return .{ 0, 1 };
        var lo = self.src.tMs(0);
        var hi = self.src.tMs(self.n -| 1);
        const b = &self.keep.b;
        if (self.b_on and b.count() > 0) {
            lo = @min(lo, b.tMs(0) + self.keep.b_shift);
            hi = @max(hi, b.tMs(b.count() - 1) + self.keep.b_shift);
        }
        return .{ lo, if (hi > lo) hi else lo + 1 };
    }

    const Strip = struct {
        r: ui.Rect,
        lo: f32,
        hi: f32,

        fn x(st: Strip, t: f32) f32 {
            return st.r.x + st.r.width * (t - st.lo) / (st.hi - st.lo);
        }

        fn span(st: Strip, src: *const Source, shift: f32) void {
            const r = st.r;
            ui.fillRect(r, ui.surface_low);
            if (src.count() == 0) return;
            const a = st.x(src.tMs(0) + shift);
            const b = st.x(src.tMs(src.count() - 1) + shift);
            ui.fillXywh(a, r.y, @max(2, b - a), r.height, ui.raised);
        }

        fn records(st: Strip, src: *const Source, shift: f32, show_lost: bool, rr: ?*const rerun_mod.Rerun) void {
            const r = st.r;
            for (0..src.count()) |i| {
                const rec = src.recAt(i);
                const x0 = st.x(src.tMs(i) + shift);
                if (show_lost and source.found(rec) == false) ui.fillXywh(x0, r.y, 2, r.height, ui.red);
                if (rr) |re| if (re.disagrees(src, i)) ui.fillXywh(x0, r.y + r.height / 2, 2, r.height / 2, ui.teal);
                if (i > 0 and rec.dropped != src.recAt(i - 1).dropped) ui.fillXywh(x0 - 1, r.y, 3, r.height / 2, ui.amber);
            }
        }

        fn window(st: Strip, v0: f32, v1: f32) void {
            const r = st.r;
            const a = @max(st.x(v0), r.x);
            const b = @min(st.x(v1), r.x + r.width);
            ui.frame(ui.rect(a, r.y - 2, @max(2, b - a), r.height + 4), ui.muted);
        }

        fn cursor(st: Strip, t: f32, col: ui.Color) void {
            ui.fillXywh(st.x(t) - 1, st.r.y - 3, 3, st.r.height + 6, col);
        }
    };

    fn drawTimeline(self: *Session) void {
        const tl = self.timeline;
        const src = &self.src;
        const keep = self.keep;
        const lo, const hi = self.timeAxis();
        const a: Strip = .{ .r = ui.rect(tl.x, tl.y, tl.width, timeline_h), .lo = lo, .hi = hi };
        a.span(src, 0);
        if (self.n > 0) {
            const show_lost = src.kind != .csv and keep.detect_on and (if (src.kind == .live) self.single else true);
            a.records(src, 0, show_lost, &self.rr);
            a.window(self.view0, self.view1);
            a.cursor(src.tMs(self.idx), ui.text_col);
        }
        const state = if (self.paused) "paused" else if (src.kind == .live) "live" else "playing";
        const l = if (src.kind == .live) state else fmt.str(&self.lb, "{s} {d:.2}x", .{ state, speeds[self.speed_i] });
        ui.text(ui.pad, a.r.y + (a.r.height - ui.line_h) / 2, if (self.paused) ui.muted else ui.green, l);

        if (self.b_on == false) return;
        const b: Strip = .{ .r = ui.rect(tl.x, tl.y + timeline_h + timeline_gap, tl.width, timeline_h), .lo = lo, .hi = hi };
        b.span(&keep.b, keep.b_shift);
        b.records(&keep.b, keep.b_shift, keep.detect_on, null);
        if (self.n > 0) b.window(self.view0, self.view1);
        if (self.b_idx) |bi| b.cursor(keep.b.tMs(bi) + keep.b_shift, ui.b_color);
        var sb: [32]u8 = undefined;
        var vb: [32]u8 = undefined;
        const name = fmt.str(&self.lb, "B {s}", .{fmt.clip(fmt.baseName(keep.b_path.slice()), 12)});
        ui.text(ui.pad, b.r.y + (b.r.height - ui.line_h) / 2, ui.b_color, name);
        if (keep.b_shift != 0) ui.textRight(ui.pad + label_w - 12, b.r.y + (b.r.height - ui.line_h) / 2, ui.faint, fmt.str(&vb, "{s} ms", .{fmt.signed(&sb, keep.b_shift, 0)}));
    }

    fn drawPlots(self: *Session) void {
        const src = &self.src;
        const keep = self.keep;
        const l = &self.lay;
        const pr = self.plots_r;
        var pc_offset: plots.Series = .{ .color = ui.teal, .kind = .pc, .index = @backingInt(plots.Pc.offset) };
        source.copyName(&pc_offset.name, "pc offset px");
        for (0..l.shown) |s| {
            const k = self.plot_first + s;
            const se = &self.series[k];
            const py = l.plots_y + fl(s) * (l.plot_h + plot_gap);
            const area = ui.rect(pr.x, py, pr.width, l.plot_h);
            var lo: f32 = 0;
            var hi: f32 = 0;
            const with_pc = se.kind == .fixed and se.index == @backingInt(plots.Fixed.offset) and self.rr.algo != null;
            const bk: ?usize = if (self.b_on) self.b_match[k] else null;
            var ly: [3]plots.Layer = undefined;
            var n_ly: usize = 0;
            ly[n_ly] = .{ .s = .of(src, &self.rr, se), .color = se.color };
            n_ly += 1;
            if (with_pc) {
                ly[n_ly] = .{ .s = .of(src, &self.rr, &pc_offset), .color = ui.teal };
                n_ly += 1;
            }
            if (bk) |bi| {
                ly[n_ly] = .{ .s = .of(&keep.b, &self.rr, &self.b_series[bi]), .color = ui.b_color };
                ly[n_ly].s.shift = keep.b_shift;
                n_ly += 1;
            }
            plots.drawPlot(ly[0..n_ly], area, self.view0, self.view1, &lo, &hi);

            const pc_idle = se.kind == .pc and self.rr.algo == null;
            var name_w = label_w - 12;
            if (bk) |bi| {
                const bv = if (self.b_idx) |bx| plots.valueAt(&keep.b, &self.rr, &self.b_series[bi], bx) else std.math.nan(f32);
                const vs = fmt.value(&self.val, bv);
                ui.textRight(ui.pad + label_w - 12, py + 2, ui.b_color, vs);
                name_w -= ui.textWidth(vs) + 8;
            }
            ui.text(ui.pad, py + 2, if (pc_idle) ui.faint else se.color, fmt.clip(se.nameStr(), @as(i32, @intFromFloat(name_w / ui.char_w))));
            ui.textRight(ui.pad + label_w - 12, py + l.plot_h - ui.line_h, ui.text_col, fmt.value(&self.val, plots.valueAt(src, &self.rr, se, self.idx)));
            if (with_pc) {
                const vs = fmt.value(&self.val, plots.seriesValue(src, &self.rr, self.idx, &pc_offset));
                ui.text(ui.pad, py + l.plot_h - ui.line_h, ui.teal, fmt.str(&self.lb, "pc {s}", .{vs}));
            }
            ui.text(area.x + 4, py + 1, ui.faint, fmt.value(&self.val, hi));
            ui.text(area.x + 4, py + l.plot_h - ui.line_h, ui.faint, fmt.value(&self.val, lo));
        }
        if (l.shown == 0) return;
        const tc = src.tMs(self.idx);
        if (tc >= self.view0 and tc <= self.view1) {
            const cx = pr.x + pr.width * (tc - self.view0) / (self.view1 - self.view0);
            ui.vline(cx, l.plots_y, l.plots_y + pr.height - plot_gap - 1, ui.text_col);
        }
        const yb = l.plots_y + pr.height;
        ui.text(pr.x, yb, ui.faint, self.axisLabel(self.view0));
        ui.textRight(pr.x + pr.width, yb, ui.faint, self.axisLabel(self.view1));
        if (self.n_series > l.shown) ui.text(ui.pad, yb, ui.faint, fmt.str(&self.lb, "{d}-{d} of {d}", .{ self.plot_first + 1, self.plot_first + l.shown, self.n_series }));
    }

    fn axisLabel(self: *Session, t: f32) []const u8 {
        const t_new = self.src.tMs(self.n - 1);
        if (self.src.kind == .live and t >= t_new) return "now";
        if (self.src.kind == .live) return fmt.str(&self.lb, "{d:.1} s", .{(t - t_new) / 1000});
        if (self.src.time_is_rows) return fmt.str(&self.lb, "row {d:.0}", .{t});
        return fmt.str(&self.lb, "{d:.0} ms", .{t});
    }

    fn drawSidebar(self: *Session) void {
        const l = &self.lay;
        const keep = self.keep;
        const sb_x = l.sb_x;
        ui.fillXywh(sb_x, 0, sidebar_w, l.oh, ui.surface);
        ui.vline(sb_x, 0, l.oh, ui.line_col);
        const x = sb_x + ui.pad;
        const xr = l.ow - ui.pad;
        var col: Column = .{ .x = x, .xr = xr, .y = 0, .bottom = l.oh - ui.pad, .max_chars = @intFromFloat((xr - x) / ui.char_w) };

        const bar_h = ui.line_h + 10;
        ui.fillXywh(sb_x, 0, sidebar_w, bar_h, ui.bar);
        ui.title(x, 5, ui.bar_text, "DRAGSTER");
        ui.title(x + ui.titleWidth("DRAGSTER") + 10, 5, ui.bar_muted, if (self.src.kind == .live) "LIVE" else "LOG");
        const state = if (self.src.kind == .live)
            fmt.str(&self.lb, "{s}  {d:.0} fps", .{ if (self.paused) "PAUSED" else "REC", self.fps })
        else if (self.paused) "PAUSED" else "PLAYING";
        ui.textRight(xr, 5, ui.bar_text, state);
        col.y = bar_h + 10;

        self.drawRunBoxes(&col);
        self.drawTabs(&col);
        if (keep.tab != .detect) self.menu.box = std.mem.zeroes(ui.Rect);
        if (keep.tab != .camera) self.cam.drawn = false;
        switch (keep.tab) {
            .detect => self.drawDetectTab(&col),
            .camera => self.drawCameraTab(&col),
            .run => self.drawRunTab(&col),
            .keys => drawKeysTab(&col),
        }
        if (keep.tab != .detect or self.src.kind == .csv or self.single == false) self.tn.draw(x, xr, col.y, 0);
    }

    fn drawRunBoxes(self: *Session, col: *Column) void {
        const keep = self.keep;
        const m = &keep.menu;
        const open_a = m.open and m.for_ == .a;
        if (self.src.kind == .live) {
            col.y = runs.drawBox(&m.box_a, col.x, col.xr, col.y + 4, "A", fmt.str(&self.lb, "live  {s}", .{self.arg}), ui.text_col, null, open_a);
            m.box_b = std.mem.zeroes(ui.Rect);
            const st = self.status.slice();
            col.line(if (std.mem.startsWith(u8, st, "streaming")) ui.text_col else ui.red, fmt.clip(st, col.max_chars));
        } else {
            col.y = runs.drawBox(&m.box_a, col.x, col.xr, col.y + 4, "A", fmt.baseName(self.src.path), ui.text_col, null, open_a);
            if (self.src.kind == .log) {
                var sb: [32]u8 = undefined;
                const right: ?[]const u8 = if (keep.b_open) fmt.str(&self.lb, "{s} ms", .{fmt.signed(&sb, keep.b_shift, 0)}) else null;
                const name = if (keep.b_open) fmt.baseName(keep.b_path.slice()) else "none  (B to compare)";
                col.y = runs.drawBox(&m.box_b, col.x, col.xr, col.y, "B", name, if (keep.b_open) ui.b_color else ui.faint, right, m.open and m.for_ == .b);
            } else {
                m.box_b = std.mem.zeroes(ui.Rect);
            }
        }
        if (self.rec != null) {
            const l = if (self.src.time_is_rows)
                fmt.str(&self.lb, "{d} / {d}", .{ self.idx + 1, self.n })
            else
                fmt.str(&self.lb, "{d} / {d}   {d:.1} ms", .{ self.idx + 1, self.n, self.src.tMs(self.idx) });
            col.row(if (self.src.kind == .csv) "row" else "record", ui.text_col, l);
        }
        col.y += 4;
    }

    fn drawTabs(self: *Session, col: *Column) void {
        const tw = (col.xr - col.x + 12) / n_tabs;
        const th = ui.line_h + 8;
        ui.hline(self.lay.sb_x, self.lay.ow, col.y + th, ui.line_col);
        for (0..n_tabs) |t| {
            const r = ui.rect(col.x - 6 + tw * fl(t), col.y, tw, th);
            self.tab_rect[t] = r;
            const on = @backingInt(self.keep.tab) == t;
            if (on) {
                ui.fillRect(ui.rect(r.x, r.y, r.width, r.height + 1), ui.raised);
                ui.fillXywh(r.x, r.y, r.width, 2, ui.amber);
            }
            const l = fmt.str(&self.lb, "{d} {s}", .{ t + 1, tab_names[t] });
            ui.title(r.x + (r.width - ui.titleWidth(l)) / 2, r.y + 5, if (on) ui.amber else ui.faint, l);
        }
        col.y += th + 10;
    }

    fn drawDetectTab(self: *Session, col: *Column) void {
        if (self.src.kind == .csv) return col.line(ui.faint, "no frames: only metrics in this run");
        const lb = &self.lb;
        col.y = self.menu.drawBox(col.x, col.xr, col.y, self.algo_sel, ui.algoColor(self.algo_sel));
        if (self.keep.detect_on == false) {
            col.line(ui.faint, "off  (D to switch on)");
        } else if (self.single == false) {
            col.line(ui.faint, "              offset    head");
            for (0..self.n_algos) |a| {
                const res = &self.det[a].res;
                var ob: [16]u8 = undefined;
                var hb: [16]u8 = undefined;
                const off = if (res.found) fmt.signed(&ob, res.offset_px, 1) else "-";
                const hd = if (res.found and std.math.isNan(res.heading_deg) == false) fmt.signed(&hb, res.heading_deg, 1) else "-";
                col.line(if (res.found) ui.algoColor(a) else ui.faint, fmt.str(lb, "{s:<11} {s:>8} {s:>7}", .{ tune.algoName(a), off, hd }));
            }
        } else if (self.px != null) {
            self.drawResults(col);
        }
        const rr = &self.rr;
        if (rr.algo != null and rr.n > 0) {
            const l = if (rr.done < rr.n)
                fmt.str(lb, "{d} / {d}  {d:.0}%", .{ rr.done, rr.n, 100.0 * fl(rr.done) / fl(rr.n) })
            else
                fmt.str(lb, "{d} differ  max {d:.2} px", .{ rr.disagree, rr.max_abs });
            col.row("whole run", if (rr.done < rr.n) ui.muted else if (rr.disagree > 0) ui.amber else ui.green, l);
            var lost_b: [64]u8 = undefined;
            const lost = fmt.str(&lost_b, "  lost  robot {d}  pc {d}", .{ rr.robot_lost, rr.pc_lost });
            const avg = if (rr.both > 0) fmt.str(lb, "avg {d:.2} px", .{rr.sum_abs / @as(f64, @floatFromInt(rr.both))}) else "-";
            col.row(lost, ui.text_col, avg);
        }
        col.y += 6;
        if (self.single) {
            col.heading("TUNING");
            self.tn.draw(col.x, col.xr, col.y, @intFromFloat(@floor((col.bottom - ui.line_h - col.y) / ui.line_h)));
            ui.text(col.x, col.bottom - ui.line_h, ui.faint, "Up/Down knob  - + change  X reset  P save");
        }
    }

    fn drawResults(self: *Session, col: *Column) void {
        const d = &self.det[self.algo_sel];
        const x = col.x;
        const rx = x + ui.textWidth("robot  ");
        ui.text(x, col.y, ui.algoColor(self.algo_sel), if (self.src.kind == .live) "line" else "pc");
        drawResult(rx, col.y, &d.res, &self.lb);
        ui.textRight(col.xr, col.y, ui.faint, fmt.str(&self.val, "{d:.0} us", .{d.us}));
        col.y += ui.line_h;
        if (self.src.kind == .live) return;
        const robot = &self.robot_res;
        ui.text(x, col.y, ui.robot, "robot");
        drawResult(rx, col.y, robot, &self.lb);
        if (d.res.found and robot.found) {
            const d_off = d.res.offset_px - robot.offset_px;
            const d_hd = d.res.heading_deg - robot.heading_deg;
            const same = @abs(d_off) < 0.05 and (@abs(d_hd) < 0.05 or std.math.isNan(d_hd));
            ui.textRight(col.xr, col.y, if (same) ui.green else ui.amber, if (same) "same" else fmt.signed(&self.val, d_off, 2));
        }
        col.y += ui.line_h;
        if (self.b_det) |*bd| {
            ui.text(x, col.y, ui.b_color, "B pc");
            drawResult(rx, col.y, &bd.res, &self.lb);
            if (d.res.found and bd.res.found) ui.textRight(col.xr, col.y, ui.muted, fmt.signed(&self.val, bd.res.offset_px - d.res.offset_px, 2));
            col.y += ui.line_h;
        }
    }

    fn drawResult(x: f32, y: f32, res: *const c.line_result_t, buf: []u8) void {
        if (res.found) {
            ui.text(x, y, ui.text_col, formatResult(buf, res));
        } else {
            ui.text(x, y, ui.red, "no line found");
        }
    }

    fn drawCameraTab(self: *Session, col: *Column) void {
        if (self.px != null) {
            col.heading("FOCUS");
            col.row("sharpness  (R reset best)", ui.text_col, fmt.value(&self.val, self.sharp));
            const br = ui.rect(col.x, col.y + 2, col.xr - col.x, 8);
            ui.fillRect(br, ui.raised);
            if (self.best > 0) {
                const ratio = self.sharp / self.best;
                ui.fillXywh(br.x, br.y, br.width * ratio, br.height, if (ratio > 0.97) ui.green else ui.amber);
            }
            col.y += 22;
        }
        if (self.px != null and self.histo.total > 0) self.drawHistogram(col);
        col.heading("CAMERA CONTROL");
        if (self.src.kind != .live) {
            col.line(ui.faint, "live only (O, first entry)");
        } else if (self.cam_err.isEmpty() == false) {
            col.line(ui.red, fmt.clip(self.cam_err.slice(), col.max_chars));
            col.line(ui.faint, "reconnect the Teensy to try again");
        } else if (std.mem.startsWith(u8, self.status.slice(), "streaming")) {
            col.y = self.cam.draw(col.x, col.xr, col.y);
            ui.text(col.x, col.bottom - ui.line_h, ui.faint, "Up/Down  - + change  Bksp auto  P save");
        } else {
            col.line(ui.faint, "no camera connected");
        }
    }

    fn threshold(self: *const Session) ?i32 {
        if (self.single == false) return null;
        var thr: ?i32 = null;
        for (0..tune.knobCount()) |kb| {
            if (std.mem.eql(u8, tune.knobName(kb), "threshold") and tune.usedBy(kb, self.algo_sel))
                thr = @intFromFloat(c.line_knob_get(self.cur.?, tune.knob(kb)));
        }
        return thr;
    }

    fn drawHistogram(self: *Session, col: *Column) void {
        const h = &self.histo;
        const x = col.x;
        col.heading("HISTOGRAM");
        const thr = self.threshold();
        h.draw(ui.rect(x, col.y + 2, col.xr - x, 70), thr);
        col.y += 76;
        var tx = x;
        ui.text(tx, col.y, ui.cyan, "otsu");
        tx += ui.textWidth("otsu ");
        ui.text(tx, col.y, ui.text_col, fmt.str(&self.val, "{d}", .{h.otsu}));
        tx += ui.textWidth("000  ");
        if (thr) |t| {
            ui.text(tx, col.y, ui.amber, "thr");
            ui.text(tx + ui.textWidth("thr "), col.y, ui.text_col, fmt.str(&self.val, "{d}", .{t}));
        }
        ui.textRight(col.xr, col.y, ui.text_col, fmt.str(&self.lb, "{d}..{d} avg {d:.0}", .{ h.min, h.max, h.mean }));
        col.y += ui.line_h;
        col.row("clipped (0 or 255)", if (h.sat > 0.01) ui.amber else ui.text_col, fmt.str(&self.lb, "{d:.1}%", .{100 * h.sat}));
        col.y += 6;
    }

    fn drawRunTab(self: *Session, col: *Column) void {
        const src = &self.src;
        const lb = &self.lb;
        const n = self.n;
        if (self.src.kind == .live) {
            col.heading("CAMERA");
            col.row("frame", ui.text_col, if (n > 0) fmt.str(lb, "{d} x {d}   {d:.1} fps", .{ src.hdr.width, src.hdr.height, self.fps }) else "-");
            const dur: f32 = if (n > 1) (src.tMs(n - 1) - src.tMs(0)) / 1000 else 0;
            col.row("buffer", ui.text_col, fmt.str(lb, "{d} frames  {d:.1} s", .{ n, dur }));
        } else {
            self.drawRunInfo(col);
        }
        col.y += 6;
        if (self.rec) |r| {
            if (self.src.kind != .csv) {
                col.heading("FRAME");
                if (self.src.kind != .live) {
                    const dfr: u32 = if (self.idx > 0) r.frame_no -% src.recAt(self.idx - 1).frame_no else 0;
                    col.row("camera frame", ui.text_col, fmt.str(lb, "{d}  (+{d})", .{ r.frame_no, dfr }));
                }
                col.row("loop", ui.text_col, fmt.str(lb, "{d:.2} ms", .{fl(r.loop_us) / 1000}));
                col.row("detect", ui.text_col, fmt.str(lb, "{d} us", .{r.detect_us}));
                col.y += 6;
            }
        }
        if (self.b_on) self.drawRunB(col);
    }

    fn drawRunInfo(self: *Session, col: *Column) void {
        const src = &self.src;
        const lb = &self.lb;
        const n = self.n;
        col.heading("RUN");
        const note = source.cstr(&src.hdr.note);
        if (note.len > 0) col.line(ui.muted, fmt.clip(note, col.max_chars));
        const dur = src.tMs(n - 1);
        const l = if (src.time_is_rows)
            fmt.str(lb, "{d}", .{n})
        else
            fmt.str(lb, "{d} in {d:.2} s ({d:.0}/s)", .{ n, dur / 1000, if (dur > 0) fl(n - 1) * 1000 / dur else 0 });
        col.row(if (self.src.kind == .csv) "rows" else "frames", ui.text_col, l);
        if (self.src.kind != .csv) col.row("dropped", if (src.dropped() > 0) ui.red else ui.text_col, fmt.str(lb, "{d}", .{src.dropped()}));
        if (src.csv.cols > 0) {
            col.row("metrics", ui.text_col, fmt.str(lb, "{d} from {s}.csv", .{ self.n_csv_series, fmt.baseName(src.csv_path) }));
        } else {
            col.row("metrics", ui.faint, "no CSV");
        }
        if (self.src.kind == .csv) return;
        const al = source.cstr(&src.hdr.algo);
        col.row("robot algorithm", if (self.robot_algo == null) ui.red else ui.robot, if (al.len > 0) al else "?");
        if (self.robot_algo == null) {
            ui.textRight(col.xr, col.y, ui.red, "not in this build");
            col.y += ui.line_h;
        }
    }

    fn drawRunB(self: *Session, col: *Column) void {
        const b = &self.keep.b;
        const lb = &self.lb;
        col.heading("RUN B");
        const note = source.cstr(&b.hdr.note);
        if (note.len > 0) col.line(ui.muted, fmt.clip(note, col.max_chars));
        const bn = b.count();
        col.row("frames", ui.text_col, fmt.str(lb, "{d} in {d:.2} s", .{ bn, b.tMs(bn - 1) / 1000 }));
        const bal = source.cstr(&b.hdr.algo);
        col.row("robot algorithm", ui.b_color, if (bal.len > 0) bal else "?");
        if (self.b_idx == null) {
            col.row("robot now", ui.faint, "-");
        } else if (self.b_res.found == false) {
            col.row("robot now", ui.red, "no line found");
        } else {
            col.row("robot now", ui.text_col, formatResult(lb, &self.b_res));
        }
        if (self.b_det) |*d| {
            if (d.res.found) {
                col.row("pc now", ui.algoColor(self.algo_sel), formatResult(lb, &d.res));
            } else {
                col.row("pc now", ui.red, "no line found");
            }
        }
        var sb: [32]u8 = undefined;
        col.row("shift", ui.text_col, fmt.str(lb, "{s} ms  (J K)", .{fmt.signed(&sb, self.keep.b_shift, 0)}));
    }

    const key_help = [_][2][]const u8{
        .{ "Space", "play / pause" },
        .{ "[ ]  or  , .", "playback speed" },
        .{ "Left Right", "frame (Shift: 10)" },
        .{ "Home End", "first / last frame" },
        .{ "Z", "plots: whole run" },
        .{ "A  Shift+A", "next / previous algorithm" },
        .{ "D", "detection on / off" },
        .{ "E  Shift+E", "next / prev PC-robot diff" },
        .{ "O", "open another run (or live)" },
        .{ "B", "pick run B to compare" },
        .{ "J K", "shift B 10 ms (Shift: 100)" },
        .{ "S", "save the frame as PGM" },
        .{ "W", "plot window as a log" },
        .{ "V  Shift+V", "video: frames / window" },
        .{ "P", "save knobs / camera" },
        .{ "R", "reset best sharpness" },
        .{ "Tab  1-4", "switch tab" },
        .{ "T  C", "detect / camera tab" },
        .{ "Q  Esc", "quit" },
    };

    fn drawKeysTab(col: *Column) void {
        const kx = col.x + ui.char_w * 14;
        for (key_help) |kv| {
            if (col.y >= col.bottom - ui.line_h) break;
            ui.text(col.x, col.y, ui.amber, kv[0]);
            ui.text(kx, col.y, ui.muted, kv[1]);
            col.y += ui.line_h;
        }
    }

    fn exportFrame(self: *Session) void {
        const exp = if (self.exp) |*x| x else return;
        exp.frame(self.app.io) catch |err| {
            log.err("export frame: {t}", .{err});
            return self.stopExport(.failed);
        };
        exp.cur += 1;
        if (exp.done(self.n)) return self.stopExport(.finished);
        setTitle(fmt.str(&self.lb, "zview - exporting {d} / {d}  (Esc stops)", .{ exp.cur - exp.first, exp.last - exp.first + 1 }));
    }

    fn stopExport(self: *Session, how: export_mod.Export.End) void {
        var exp = self.exp orelse return;
        exp.finish(self.app.gpa, self.app.io, how);
        self.exp = null;
        setTitle(self.win_title.slice());
    }
};

const usage =
    \\usage: zview [--runs DIR] [run.log [metrics.csv] | metrics.csv | serial-port | DIR]
    \\
    \\  run.log      play a run log (its .csv next to it is loaded too)
    \\  metrics.csv  plot a CSV without frames
    \\  serial-port  live view from the Teensy (default /dev/ttyACM0)
    \\  DIR          same as --runs DIR
    \\  --runs DIR   folder the run picker (O, B) lists logs from, for this session
    \\               (pick one in the picker with Tab to keep it for next time)
    \\
;

const Args = struct {
    source: []const u8 = "/dev/ttyACM0",
    csv: ?[]const u8 = null,
    runs_dir: ?[]const u8 = null,

    fn parse(io: Io, argv: []const [:0]const u8) !Args {
        var a: Args = .{};
        var pos: usize = 0;
        var i: usize = 1;
        while (i < argv.len) : (i += 1) {
            const arg: []const u8 = argv[i];
            if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) return error.Help;
            if (std.mem.eql(u8, arg, "--runs") or std.mem.eql(u8, arg, "-r")) {
                i += 1;
                if (i == argv.len) return error.MissingValue;
                a.runs_dir = argv[i];
            } else if (std.mem.startsWith(u8, arg, "--runs=")) {
                a.runs_dir = arg["--runs=".len..];
            } else if (std.mem.startsWith(u8, arg, "-") and arg.len > 1) {
                return error.UnknownOption;
            } else if (isDir(io, arg)) {
                a.runs_dir = arg;
            } else {
                switch (pos) {
                    0 => a.source = arg,
                    1 => a.csv = arg,
                    else => return error.TooManyArguments,
                }
                pos += 1;
            }
        }
        return a;
    }
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const argv = try init.minimal.args.toSlice(init.arena.allocator());
    const args = Args.parse(io, argv) catch |err| {
        var buf: [1024]u8 = undefined;
        var out = Io.File.stdout().writer(io, &buf);
        if (err != error.Help) try out.interface.print("zview: {t}\n", .{err});
        try out.interface.writeAll(usage);
        try out.interface.flush();
        std.process.exit(if (err == error.Help) 0 else 2);
    };

    rl.SetTraceLogLevel(rl.LOG_WARNING);
    rl.SetConfigFlags(rl.FLAG_WINDOW_RESIZABLE | rl.FLAG_VSYNC_HINT);
    rl.InitWindow(1280, 860, "zview");
    defer rl.CloseWindow();
    rl.SetExitKey(rl.KEY_NULL);
    ui.init(gpa, io);
    defer ui.deinit();

    const app: App = .{ .gpa = gpa, .io = io, .stats_on = init.environ_map.get("VIEW_STATS") != null };
    var keep: Keep = .{};
    defer keep.deinit(gpa, io);
    const first = args.source;
    if (isFile(io, first) == false) keep.live_port = first;
    keep.menu.loadDir(gpa, io, init.environ_map.get("HOME") orelse "");
    if (args.runs_dir) |d| keep.menu.dir.set(d);

    var path_buf: [512]u8 = undefined;
    var prev_buf: [512]u8 = undefined;
    var path = fmt.str(&path_buf, "{s}", .{first});
    var prev: []const u8 = "";
    var csv_arg: ?[]const u8 = args.csv;
    const s = try gpa.create(Session);
    defer gpa.destroy(s);
    while (true) {
        var r: Result = .failed;
        if (s.open(&app, &keep, path, csv_arg)) {
            r = s.run();
            s.close();
            if (r == .next) {
                prev = fmt.str(&prev_buf, "{s}", .{path});
                path = fmt.str(&path_buf, "{s}", .{if (s.next_path.isEmpty()) keep.live_port else s.next_path.slice()});
            }
        } else |err| log.err("{s}: {t}", .{ path, err });
        csv_arg = null;
        switch (r) {
            .quit => return,
            .next => {},
            .failed => {
                if (prev.len == 0) std.process.exit(1);
                path = fmt.str(&path_buf, "{s}", .{prev});
                prev = "";
            },
        }
    }
}
