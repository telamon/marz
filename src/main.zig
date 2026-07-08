const std = @import("std");
const c = @cImport({
    @cInclude("webview/webview.h");
});
const zmd = @import("zmd");

const md_config = zmd.Config{ .root = rootPassthrough };
fn rootPassthrough(_: *std.Io.Writer, _: zmd.Node) anyerror![]const u8 {
    return "";
}

const Context = struct {
    w: c.webview_t,
    io: std.Io,
    ally: std.mem.Allocator,
    fname: []const u8,
    cache_path: []const u8,
    base: ?[:0]const u8 = null,
    theme_buf: [64]u8 = undefined,
    theme_len: usize = 0,

    fn theme(self: *const Context) []const u8 {
        return self.theme_buf[0..self.theme_len];
    }
    fn setTheme(self: *Context, t: []const u8) void {
        const len = @min(t.len, self.theme_buf.len);
        @memcpy(self.theme_buf[0..len], t[0..len]);
        self.theme_len = len;
    }
};

const Dims = struct { width: c_int = 480, height: c_int = 320 };

const runtime_html = @embedFile("./runtime.html");
const hljs_js = @embedFile("highlight.min.js");
const hljs_zig = @embedFile("zig.min.js");
const hljs_css = @embedFile("hljs.css");

fn on_keyup(seq: [*c]const u8, payload: [*c]const u8, arg: ?*anyopaque) callconv(.c) void {
    var n: usize = 0; // am aware of std.json.TokenStream;
    while (payload[n] != 0) n += 1;
    const code = payload[2 .. n - 2];

    const ctx: *Context = @ptrCast(@alignCast(arg.?)); // https://ziglang.org/documentation/master/#Alignment
    std.debug.print("on_keyup<{s}>\n", .{code});
    if (code.len == 1) {
        switch (code[0]) {
            'r' => {
                if (!std.mem.eql(u8, ctx.fname, "-")) {
                    renderFile(ctx) catch |err| {
                        std.debug.print("Reload failed: {}", .{err});
                    };
                }
            },
            'q' => c.webview_terminate(ctx.w),
            else => {},
        }
    }
    c.webview_return(ctx.w, seq, 0, "");
}

fn on_save(seq: [*c]const u8, req: [*c]const u8, arg: ?*anyopaque) callconv(.c) void {
    const ctx: *Context = @ptrCast(@alignCast(arg.?));
    var n: usize = 0;
    while (req[n] != 0) n += 1;
    if (n >= 4) saveState(ctx, req[2 .. n - 2]) catch {};
    c.webview_return(ctx.w, seq, 0, "");
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    const ally = init.gpa;

    const w = c.webview_create(0, null);
    defer c.webview_destroy(w);

    const fname = try parseArgs(init);
    defer ally.free(fname);

    const cache_dir = try cacheDir(init, ally);
    defer ally.free(cache_dir);
    std.Io.Dir.cwd().createDirPath(io, cache_dir) catch {};
    const cache_path = try std.fmt.allocPrint(ally, "{s}/state", .{cache_dir});
    defer ally.free(cache_path);

    const base = try baseUri(fname, io, ally);
    defer if (base) |b| ally.free(b);

    var ctx = Context{
        .w = w,
        .io = io,
        .ally = ally,
        .fname = fname,
        .cache_path = cache_path,
        .base = base,
    };
    ctx.setTheme("default-dark");
    const dims = loadState(&ctx);
    c.webview_set_size(w, dims.width, dims.height, c.WEBVIEW_HINT_NONE);

    const name = std.fs.path.basename(fname);
    var title: std.ArrayList(u8) = .empty;
    defer title.deinit(ally);
    if (std.fs.path.dirname(fname)) |dir| {
        try title.print(ally, "{s}/{s}{c}", .{ std.fs.path.basename(dir), name, 0 });
    } else {
        try title.print(ally, "{s}{c}", .{ name, 0 });
    }
    c.webview_set_title(w, title.items.ptr);

    c.webview_bind(w, "z_keyup", on_keyup, &ctx);
    c.webview_bind(w, "z_save", on_save, &ctx);

    try renderFile(&ctx);

    c.webview_run(w);
    std.debug.print("Ok, bye bye now\n", .{});
}

fn renderFile(ctx: *Context) !void {
    const markdown = try parseFile(ctx.fname, ctx.io, ctx.ally);
    defer ctx.ally.free(markdown);

    var buffer: std.Io.Writer.Allocating = .init(ctx.ally);
    defer buffer.deinit();

    const head_end = std.mem.indexOf(u8, runtime_html, "</head>") orelse runtime_html.len;
    try buffer.writer.writeAll(runtime_html[0..head_end]);
    try buffer.writer.writeAll("<style>");
    try buffer.writer.writeAll(hljs_css);
    try buffer.writer.writeAll("</style>");
    try buffer.writer.writeAll(runtime_html[head_end..]);

    try zmd.parseSlice(markdown, &buffer.writer, md_config);

    try buffer.writer.writeAll("<script>");
    try buffer.writer.writeAll(hljs_js);
    try buffer.writer.writeAll("</script><script>");
    try buffer.writer.writeAll(hljs_zig);
    try buffer.writer.writeAll("</script><script>hljs.highlightAll()</script>");

    try buffer.writer.print(
        "<script>(function(t){{document.body.dataset.theme=t;var s=document.getElementById('theme');if(s)s.value=t;}})('{s}')</script>",
        .{ctx.theme()},
    );
    try buffer.writer.writeByte(0);

    const html_ptr = buffer.writer.buffered().ptr;
    if (ctx.base) |b| {
        c.webview_set_html_base(ctx.w, html_ptr, b.ptr);
    } else {
        c.webview_set_html(ctx.w, html_ptr);
    }
}

fn cacheDir(init: std.process.Init, ally: std.mem.Allocator) ![]const u8 {
    if (init.environ_map.get("XDG_CACHE_HOME")) |xdg| {
        return std.fmt.allocPrint(ally, "{s}/marz", .{xdg});
    }
    const home = init.environ_map.get("HOME") orelse ".";
    return std.fmt.allocPrint(ally, "{s}/.cache/marz", .{home});
}

fn loadState(ctx: *Context) Dims {
    var dims = Dims{};
    const data = std.Io.Dir.cwd().readFileAlloc(ctx.io, ctx.cache_path, ctx.ally, .unlimited) catch return dims;
    defer ctx.ally.free(data);
    var it = std.mem.tokenizeAny(u8, data, " \t\r\n");
    if (it.next()) |t| ctx.setTheme(t);
    if (it.next()) |wv| dims.width = std.fmt.parseInt(c_int, wv, 10) catch dims.width;
    if (it.next()) |hv| dims.height = std.fmt.parseInt(c_int, hv, 10) catch dims.height;
    return dims;
}

fn saveState(ctx: *Context, s: []const u8) !void {
    var it = std.mem.tokenizeAny(u8, s, " \t\r\n");
    const t = it.next() orelse return;
    ctx.setTheme(t);
    const wtok = it.next() orelse return;
    const htok = it.next() orelse return;
    var buf: [128]u8 = undefined;
    const line = try std.fmt.bufPrint(&buf, "{s} {s} {s}\n", .{ t, wtok, htok });
    try std.Io.Dir.cwd().writeFile(ctx.io, .{ .sub_path = ctx.cache_path, .data = line });
}

fn baseUri(fname: []const u8, io: std.Io, ally: std.mem.Allocator) !?[:0]const u8 {
    if (std.mem.eql(u8, fname, "-")) return null;
    const dir = std.fs.path.dirname(fname) orelse ".";
    const cwd = try std.process.currentPathAlloc(io, ally);
    defer ally.free(cwd);
    const abs = try std.fs.path.resolve(ally, &.{ cwd, dir });
    defer ally.free(abs);
    return try std.fmt.allocPrintSentinel(ally, "file://{s}/", .{abs}, 0);
}

fn parseArgs(init: std.process.Init) ![]const u8 {
    var args = init.minimal.args.iterate();
    defer args.deinit();

    _ = args.skip();
    const filename = args.next() orelse "-";
    return init.gpa.dupe(u8, filename);
}

fn parseFile(fname: []const u8, io: std.Io, ally: std.mem.Allocator) ![]u8 {
    if (std.mem.eql(u8, fname, "-")) {
        var buf: [4096]u8 = undefined;
        var reader = std.Io.File.stdin().reader(io, &buf);
        return reader.interface.allocRemaining(ally, .unlimited);
    }
    return std.Io.Dir.cwd().readFileAlloc(io, fname, ally, .unlimited);
}
