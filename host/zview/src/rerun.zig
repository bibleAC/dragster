const std = @import("std");
const c = @import("c");
const rl = @import("raylib");
const source = @import("source.zig");

const Allocator = std.mem.Allocator;
pub const diff_px: f32 = 0.5;

pub const State = enum(u8) { todo, none, lost, found };

pub const Rerun = struct {
    algo: ?usize = null,
    params: c.line_params_t = undefined,
    n: usize = 0,
    done: usize = 0,
    state: []State = &.{},
    off: []f32 = &.{},
    buf: []u8 = &.{},
    robot_lost: usize = 0,
    pc_lost: usize = 0,
    disagree: usize = 0,
    both: usize = 0,
    sum_abs: f64 = 0,
    max_abs: f32 = 0,
    max_at: ?usize = null,

    pub fn deinit(rr: *Rerun, gpa: Allocator) void {
        gpa.free(rr.state);
        gpa.free(rr.off);
        gpa.free(rr.buf);
        rr.* = .{};
    }

    pub fn set(rr: *Rerun, gpa: Allocator, src: *const source.Source, algo: ?usize, p: ?*const c.line_params_t) void {
        const n = src.count();
        if (algo == rr.algo and n == rr.n and (algo == null or std.mem.eql(u8, std.mem.asBytes(p.?), std.mem.asBytes(&rr.params)))) return;
        if (rr.n != n or rr.state.len == 0) {
            rr.deinit(gpa);
            rr.state = gpa.alloc(State, n + 1) catch return;
            rr.off = gpa.alloc(f32, n + 1) catch return rr.deinit(gpa);
            rr.buf = gpa.alloc(u8, src.hdr.pixel_bytes + 1) catch return rr.deinit(gpa);
            rr.n = n;
        }
        rr.algo = algo;
        if (p) |pp| rr.params = pp.*;
        rr.done = 0;
        @memset(rr.state, .todo);
        @memset(rr.off, std.math.nan(f32));
        rr.robot_lost = 0;
        rr.pc_lost = 0;
        rr.disagree = 0;
        rr.both = 0;
        rr.sum_abs = 0;
        rr.max_abs = 0;
        rr.max_at = null;
    }

    pub fn step(rr: *Rerun, io: std.Io, src: *source.Source, budget_s: f64) void {
        const a = rr.algo orelse return;
        if (rr.done >= rr.n) return;
        const f = c.line_algos[a].@"fn".?;
        const w: c_int = src.hdr.width;
        const h: c_int = src.hdr.height;
        const t0 = rl.GetTime();
        while (rr.done < rr.n and rl.GetTime() - t0 < budget_s) {
            const i = rr.done;
            rr.done += 1;
            if (src.readPixels(io, i, rr.buf) == null) {
                rr.state[i] = .none;
                continue;
            }
            var res: c.line_result_t = undefined;
            _ = f(rr.buf.ptr, w, h, &rr.params, &res, null);
            rr.state[i] = if (res.found) .found else .lost;
            if (res.found) rr.off[i] = res.offset_px;
            const r = src.recAt(i);
            const robot = source.found(r);
            if (robot == false) rr.robot_lost += 1;
            if (res.found == false) rr.pc_lost += 1;
            if (robot and res.found) {
                const d = @abs(res.offset_px - r.offset_px);
                rr.both += 1;
                rr.sum_abs += d;
                if (d > rr.max_abs or rr.max_at == null) {
                    rr.max_abs = d;
                    rr.max_at = i;
                }
                if (d > diff_px) rr.disagree += 1;
            } else if (robot != res.found) {
                rr.disagree += 1;
            }
        }
    }

    pub fn diff(rr: *const Rerun, src: *const source.Source, i: usize) f32 {
        if (rr.algo == null or i >= rr.n or rr.state[i] != .found) return std.math.nan(f32);
        const r = src.recAt(i);
        return if (source.found(r)) rr.off[i] - r.offset_px else std.math.nan(f32);
    }

    pub fn disagrees(rr: *const Rerun, src: *const source.Source, i: usize) bool {
        if (rr.algo == null or i >= rr.n or rr.state[i] == .todo or rr.state[i] == .none) return false;
        const robot = source.found(src.recAt(i));
        const pc = rr.state[i] == .found;
        if (robot != pc) return true;
        return pc and @abs(rr.diff(src, i)) > diff_px;
    }
};
