const std = @import("std");
const log = std.log.scoped(.ui);
const rl = @import("raylib");
const c = @import("c");

pub const Color = rl.Color;
pub const Rect = rl.Rectangle;
pub const Vec2 = rl.Vector2;

fn hex(v: u24) Color {
    return .{ .r = @truncate(v >> 16), .g = @truncate(v >> 8), .b = @truncate(v), .a = 255 };
}

pub const desk = hex(0x171613);
pub const surface = hex(0x211f1b);
pub const surface_low = hex(0x1b1a16);
pub const raised = hex(0x2a2722);
pub const hover = hex(0x34302a);
pub const line_col = hex(0x3a362f);
pub const line_soft = hex(0x2f2c26);
pub const text_col = hex(0xe8e0cc);
pub const muted = hex(0x9a917e);
pub const faint = hex(0x6b6455);
pub const amber = hex(0xf2a93b);
pub const amber_light = hex(0xffc56b);
pub const orange = hex(0xe8612c);
pub const teal = hex(0x5fa39c);
pub const green = hex(0x8fd69b);
pub const red = hex(0xd0533a);
pub const blue = hex(0x6f9fc0);
pub const cyan = hex(0x8ccbe0);
pub const bar = hex(0xe6dfcd);
pub const bar_text = hex(0x2a2620);
pub const bar_muted = hex(0x6b6352);
pub const b_color = hex(0xd2a8d6);
pub const robot = hex(0xf6f3ec);

pub const algo_colors = [_]Color{
    hex(0xf2a93b), hex(0x8fd69b), hex(0x6f9fc0), hex(0xe07fb0),
    hex(0x7cc2ba), hex(0xd0533a), hex(0xffc56b), hex(0x8ccbe0),
};

pub fn algoColor(algo: usize) Color {
    return algo_colors[algo % algo_colors.len];
}

pub const font_px = 15;
pub const pad: f32 = 12;

pub var char_w: f32 = 12;
pub var line_h: f32 = 18;

const first_glyph = ' ';
const n_glyphs = '~' - ' ' + 1;

const Font = struct {
    tex: rl.Texture2D = std.mem.zeroes(rl.Texture2D),
    recs: [n_glyphs]Rect = undefined,
    glyphs: [n_glyphs]rl.GlyphInfo = undefined,
    height: f32 = 10,
    scale: f32 = 1,
    ok: bool = false,
};

var mono: Font = .{};
var display: Font = .{};
var atlas: rl.Texture2D = std.mem.zeroes(rl.Texture2D);

fn findFont(gpa: std.mem.Allocator, io: std.Io, family: []const u8, path_out: []u8) ?[:0]u8 {
    const res = std.process.run(gpa, io, .{
        .argv = &.{ "fc-match", "-f", "%{family[0]}\n%{file}", family },
    }) catch return null;
    defer gpa.free(res.stdout);
    defer gpa.free(res.stderr);
    var it = std.mem.splitScalar(u8, res.stdout, '\n');
    const found = it.next() orelse return null;
    const file = it.next() orelse return null;
    if (file.len == 0 or file.len >= path_out.len) return null;
    if (std.ascii.startsWithIgnoreCase(found, family[0..6]) == false)
        log.warn("\"{s}\" not installed, using \"{s}\"", .{ family, found });
    @memcpy(path_out[0..file.len], file);
    path_out[file.len] = 0;
    return path_out[0..file.len :0];
}

const Loaded = struct { glyphs: []rl.GlyphInfo, px: c_int };

fn loadGlyphs(gpa: std.mem.Allocator, io: std.Io, family: []const u8) ?Loaded {
    var path: [512]u8 = undefined;
    const p = findFont(gpa, io, family, &path) orelse {
        log.warn("no font found for \"{s}\"", .{family});
        return null;
    };
    var size: c_int = 0;
    const data = rl.LoadFileData(p.ptr, &size);
    if (data == null) return null;
    defer rl.UnloadFileData(data);
    var count: c_int = 0;
    const px = pixelHeight(data[0..@intCast(size)]);
    const glyphs = rl.LoadFontData(data, size, px, null, n_glyphs, rl.FONT_DEFAULT, &count);
    if (glyphs == null or count != n_glyphs) return null;
    return .{ .glyphs = glyphs[0..n_glyphs], .px = px };
}

fn be16(b: []const u8, at: usize) u16 {
    return std.mem.readInt(u16, b[at..][0..2], .big);
}

fn pixelHeight(ttf: []const u8) c_int {
    if (ttf.len < 12) return font_px;
    var upem: f32 = 0;
    var span: f32 = 0;
    for (0..be16(ttf, 4)) |t| {
        const rec = 12 + 16 * t;
        if (rec + 16 > ttf.len) break;
        const tag = ttf[rec..][0..4];
        const off = std.mem.readInt(u32, ttf[rec + 8 ..][0..4], .big);
        if (off + 20 > ttf.len) continue;
        if (std.mem.eql(u8, tag, "head")) upem = @floatFromInt(be16(ttf, off + 18));
        if (std.mem.eql(u8, tag, "hhea")) {
            const asc: i16 = @bitCast(be16(ttf, off + 4));
            const desc: i16 = @bitCast(be16(ttf, off + 6));
            span = @floatFromInt(@as(i32, asc) - desc);
        }
    }
    if (upem == 0 or span == 0) return font_px;
    return @intFromFloat(@round(font_px * span / upem));
}

fn fill(f: *Font, tex: rl.Texture2D, recs: []const Rect, glyphs: []const rl.GlyphInfo, px: c_int) void {
    f.tex = tex;
    @memcpy(&f.recs, recs);
    @memcpy(&f.glyphs, glyphs);
    f.height = @floatFromInt(px);
    f.scale = 1;
    f.ok = true;
}

pub fn init(gpa: std.mem.Allocator, io: std.Io) void {
    const gm = loadGlyphs(gpa, io, "MartianMono Nerd Font");
    const gd = loadGlyphs(gpa, io, "Oxanium");
    var all: [2 * n_glyphs]rl.GlyphInfo = undefined;
    var n: usize = 0;
    if (gm) |g| {
        @memcpy(all[0..n_glyphs], g.glyphs);
        n += n_glyphs;
    }
    if (gd) |g| {
        @memcpy(all[n .. n + n_glyphs], g.glyphs);
        n += n_glyphs;
    }
    if (n > 0) {
        var recs: [*c]Rect = null;
        const img = rl.GenImageFontAtlas(&all, &recs, @intCast(n), @max(if (gm) |g| g.px else 0, if (gd) |g| g.px else 0), 2, 0);
        atlas = rl.LoadTextureFromImage(img);
        rl.UnloadImage(img);
        var k: usize = 0;
        if (gm) |g| {
            fill(&mono, atlas, recs[0..n_glyphs], g.glyphs, g.px);
            k = n_glyphs;
        }
        if (gd) |g| fill(&display, atlas, recs[k .. k + n_glyphs], g.glyphs, g.px);
        rl.MemFree(recs);
        rl.SetShapesTexture(atlas, .{ .x = @floatFromInt(atlas.width - 2), .y = @floatFromInt(atlas.height - 2), .width = 1, .height = 1 });
    }
    if (gm) |g| rl.UnloadFontData(g.glyphs.ptr, n_glyphs);
    if (gd) |g| rl.UnloadFontData(g.glyphs.ptr, n_glyphs);

    if (mono.ok == false) {
        const def = rl.GetFontDefault();
        fill(&mono, def.texture, def.recs[0..n_glyphs], def.glyphs[0..n_glyphs], def.baseSize);
        mono.height = @floatFromInt(def.baseSize);
        mono.scale = 1.5;
    }
    if (display.ok == false) display = mono;
    char_w = advance(&mono, 'M');
    line_h = @ceil(mono.height * mono.scale) + 2;
}

pub fn deinit() void {
    if (atlas.id != 0) rl.UnloadTexture(atlas);
    atlas.id = 0;
}

fn glyphIndex(ch: u8) usize {
    return if (ch >= first_glyph and ch < first_glyph + n_glyphs) ch - first_glyph else '?' - first_glyph;
}

fn advance(f: *const Font, ch: u8) f32 {
    const i = glyphIndex(ch);
    const a: f32 = @floatFromInt(f.glyphs[i].advanceX);
    return (if (a > 0) a else f.recs[i].width + 1) * f.scale;
}

fn fontWidth(f: *const Font, s: []const u8) f32 {
    var w: f32 = 0;
    for (s) |ch| w += advance(f, ch);
    return w;
}

fn fontDraw(f: *const Font, x0: f32, y: f32, col: Color, s: []const u8) void {
    var x = x0;
    const yy = @round(y + (line_h - 2 - f.height * f.scale) / 2);
    for (s) |ch| {
        const i = glyphIndex(ch);
        if (ch != ' ') {
            const g = f.glyphs[i];
            const r = f.recs[i];
            const dst: Rect = .{
                .x = @round(x) + @as(f32, @floatFromInt(g.offsetX)) * f.scale,
                .y = yy + @as(f32, @floatFromInt(g.offsetY)) * f.scale,
                .width = r.width * f.scale,
                .height = r.height * f.scale,
            };
            rl.DrawTexturePro(f.tex, r, dst, .{ .x = 0, .y = 0 }, 0, col);
        }
        x += advance(f, ch);
    }
}

pub fn text(x: f32, y: f32, col: Color, s: []const u8) void {
    fontDraw(&mono, x, y, col, s);
}

pub fn textWidth(s: []const u8) f32 {
    return fontWidth(&mono, s);
}

pub fn textRight(x_right: f32, y: f32, col: Color, s: []const u8) void {
    text(x_right - textWidth(s), y, col, s);
}

pub fn title(x: f32, y: f32, col: Color, s: []const u8) void {
    fontDraw(&display, x, y, col, s);
}

pub fn titleWidth(s: []const u8) f32 {
    return fontWidth(&display, s);
}

pub fn rowKv(x: f32, x_right: f32, y: f32, label: []const u8, vc: Color, value: []const u8) void {
    text(x, y, muted, label);
    textRight(x_right, y, vc, value);
}

pub fn heading(x: f32, x_right: f32, y: f32, t: []const u8) f32 {
    title(x, y, amber, t);
    const lx = x + titleWidth(t) + 10;
    const ly = y + line_h / 2;
    if (lx < x_right) hline(lx, x_right, ly, line_col);
    return y + line_h + 4;
}

pub fn rect(x: f32, y: f32, w: f32, h: f32) Rect {
    return .{ .x = x, .y = y, .width = w, .height = h };
}

pub fn fillRect(r: Rect, col: Color) void {
    rl.DrawRectangleRec(r, col);
}

pub fn fillXywh(x: f32, y: f32, w: f32, h: f32, col: Color) void {
    rl.DrawRectangleRec(rect(x, y, w, h), col);
}

pub fn frame(r: Rect, col: Color) void {
    fillXywh(r.x, r.y, r.width, 1, col);
    fillXywh(r.x, r.y + r.height - 1, r.width, 1, col);
    fillXywh(r.x, r.y + 1, 1, r.height - 2, col);
    fillXywh(r.x + r.width - 1, r.y + 1, 1, r.height - 2, col);
}

pub fn hline(x0: f32, x1: f32, y: f32, col: Color) void {
    fillXywh(@min(x0, x1), @floor(y), @abs(x1 - x0) + 1, 1, col);
}

pub fn vline(x: f32, y0: f32, y1: f32, col: Color) void {
    fillXywh(@floor(x), @min(y0, y1), 1, @abs(y1 - y0) + 1, col);
}

pub fn line(x0: f32, y0: f32, x1: f32, y1: f32, thick: f32, col: Color) void {
    const dx = x1 - x0;
    const dy = y1 - y0;
    const len = @sqrt(dx * dx + dy * dy);
    if (len < 0.5) {
        fillXywh(@floor(x0), @floor(y0), thick, thick, col);
        return;
    }
    const ang = std.math.radiansToDegrees(std.math.atan2(dy, dx));
    rl.DrawRectanglePro(rect(x0 + 0.5, y0 + 0.5, len, thick), .{ .x = 0, .y = thick / 2 }, ang, col);
}

pub fn arrowDown(cx: f32, cy: f32, w: f32, col: Color) void {
    rl.DrawTriangle(.{ .x = cx - w / 2, .y = cy - w / 4 }, .{ .x = cx, .y = cy + w / 4 }, .{ .x = cx + w / 2, .y = cy - w / 4 }, col);
}

pub fn inRect(r: Rect, x: f32, y: f32) bool {
    return x >= r.x and x < r.x + r.width and y >= r.y and y < r.y + r.height;
}

pub fn mouse() Vec2 {
    return rl.GetMousePosition();
}

pub fn fitRect(img_w: i32, img_h: i32, area: Rect) Rect {
    const fw: f32 = @floatFromInt(img_w);
    const fh: f32 = @floatFromInt(img_h);
    const s = @min(area.width / fw, area.height / fh);
    const w = fw * s;
    const h = fh * s;
    return rect(area.x + (area.width - w) / 2, area.y + (area.height - h) / 2, w, h);
}

pub const Image = struct {
    tex: rl.Texture2D = std.mem.zeroes(rl.Texture2D),
    w: i32 = 0,
    h: i32 = 0,

    pub fn update(img: *Image, gray: []const u8, w: i32, h: i32) !void {
        if (img.tex.id != 0 and img.w == w and img.h == h) return rl.UpdateTexture(img.tex, gray.ptr);
        img.destroy();
        const src: rl.Image = .{ .data = @constCast(gray.ptr), .width = w, .height = h, .mipmaps = 1, .format = rl.PIXELFORMAT_UNCOMPRESSED_GRAYSCALE };
        img.tex = rl.LoadTextureFromImage(src);
        if (img.tex.id == 0) return error.TextureUpload;
        rl.SetTextureFilter(img.tex, rl.TEXTURE_FILTER_POINT);
        img.w = w;
        img.h = h;
    }

    pub fn destroy(img: *Image) void {
        if (img.tex.id != 0) rl.UnloadTexture(img.tex);
        img.* = .{};
    }

    pub fn draw(img: *const Image, dst: Rect) void {
        const src = rect(0, 0, @floatFromInt(img.w), @floatFromInt(img.h));
        rl.DrawTexturePro(img.tex, src, dst, .{ .x = 0, .y = 0 }, 0, rl.WHITE);
    }
};

pub const Detection = struct {
    res: c.line_result_t = std.mem.zeroes(c.line_result_t),
    dbg: c.line_debug_t = std.mem.zeroes(c.line_debug_t),
    us: f64 = 0,
};

pub fn runDetection(algo: usize, img: []const u8, w: i32, h: i32, p: *const c.line_params_t, d: *Detection) void {
    d.* = .{};
    const t0 = rl.GetTime();
    _ = c.line_algos[algo].@"fn".?(img.ptr, w, h, p, &d.res, &d.dbg);
    d.us = (rl.GetTime() - t0) * 1e6;
}

fn toScreen(dst: Rect, w: i32, h: i32, x: f32, y: f32) Vec2 {
    return .{
        .x = dst.x + x * dst.width / @as(f32, @floatFromInt(w)),
        .y = dst.y + y * dst.height / @as(f32, @floatFromInt(h)),
    };
}

pub fn refY(p: *const c.line_params_t, h: i32) f32 {
    var v: i32 = @intFromFloat(p.ref_frac * @as(f32, @floatFromInt(h)) + 0.5);
    v = std.math.clamp(v, 0, h - 1);
    return @as(f32, @floatFromInt(v)) + 0.5;
}

pub fn drawDetection(dst: Rect, w: i32, h: i32, p: *const c.line_params_t, res: *const c.line_result_t, dbg: ?*const c.line_debug_t, col: Color, with_points: bool) void {
    if (res.found == false) return;
    const yref = refY(p, h);
    const xref = 0.5 * @as(f32, @floatFromInt(w)) + res.offset_px;
    if (std.math.isNan(res.heading_deg)) {
        const a = toScreen(dst, w, h, xref, yref - 10);
        const b = toScreen(dst, w, h, xref, yref + 10);
        line(a.x, a.y, b.x, b.y, 3, col);
    } else {
        const k = @tan(res.heading_deg * (std.math.pi / 180.0));
        const fh: f32 = @floatFromInt(h);
        const a = toScreen(dst, w, h, xref + yref * k, 0);
        const b = toScreen(dst, w, h, xref + (yref - fh) * k, fh);
        line(a.x, a.y, b.x, b.y, 3, col);
    }
    if (with_points) {
        if (dbg) |d| {
            const sz = @max(4.0, 1.5 * dst.width / @as(f32, @floatFromInt(w)));
            for (0..d.n) |i| {
                const pt = toScreen(dst, w, h, d.x[i], d.y[i]);
                fillXywh(pt.x - sz / 2, pt.y - sz / 2, sz, sz, amber_light);
            }
        }
    }
}

pub fn drawRefRow(dst: Rect, w: i32, h: i32, p: *const c.line_params_t) void {
    const left = toScreen(dst, w, h, 0, refY(p, h));
    const right = toScreen(dst, w, h, @floatFromInt(w), refY(p, h));
    fillXywh(left.x - 1, left.y - 2, 26, 5, desk);
    fillXywh(right.x - 25, right.y - 2, 26, 5, desk);
    fillXywh(left.x, left.y - 1, 24, 3, cyan);
    fillXywh(right.x - 24, right.y - 1, 24, 3, cyan);
}
