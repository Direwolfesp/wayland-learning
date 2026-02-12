const std = @import("std");
const builtin = @import("builtin");

const wayland = @import("wayland");
const wl = wayland.client.wl;
const ext = wayland.client.ext;
const xdg = wayland.client.xdg;
const zxdg = wayland.client.zxdg;

const Context = struct {
    compositor: ?*wl.Compositor = null,
    shm: ?*wl.Shm = null,
    wm_base: ?*xdg.WmBase = null,
    zxdg_decoration: ?*zxdg.DecorationManagerV1 = null,
};

pub fn main() !void {
    const wl_display = try wl.Display.connect(null);
    defer wl_display.disconnect();

    const wl_registry = try wl_display.getRegistry();
    defer wl_registry.destroy();

    var ctx: Context = .{};
    wl_registry.setListener(*Context, registryListener, &ctx);
    if (wl_display.roundtrip() != .SUCCESS) return error.SetListenerFailed;

    // unpack all the optionals
    const shm = ctx.shm orelse return error.NoWlShm;
    defer shm.destroy();
    const zxdg_decoration = ctx.zxdg_decoration orelse return error.NoDecoration;
    defer zxdg_decoration.destroy();
    const compositor = ctx.compositor orelse return error.NoWlCompositor;
    defer compositor.destroy();
    const wm_base = ctx.wm_base orelse return error.NoXdgWmBase;
    defer wm_base.destroy();

    // set listener to confirm ping events
    wm_base.setListener(*Context, wmBaseListener, &ctx);

    const surface = try compositor.createSurface();
    defer surface.destroy();

    // xdg_surface will provide our desired role
    const xdg_surface = try wm_base.getXdgSurface(surface);
    defer xdg_surface.destroy();

    // create the role that will be given to our wl_surface
    const xdg_toplevel = try xdg_surface.getToplevel();
    defer xdg_toplevel.destroy();

    var running = true;
    xdg_toplevel.setTitle("Dire's Window");
    xdg_toplevel.setAppId("org.freedesktop.Bleh");
    xdg_toplevel.setListener(*bool, xdgToplevelListener, &running);

    const decoration_toplevel = try zxdg_decoration.getToplevelDecoration(xdg_toplevel);
    defer decoration_toplevel.destroy();

    decoration_toplevel.setMode(.server_side);
    surface.commit();

    xdg_surface.setListener(*wl.Surface, xdgSurfaceListener, surface);
    surface.commit();

    if (wl_display.dispatch() != .SUCCESS) return error.XdgListenerDispatchError;

    const buffer = try getBuf(shm);
    surface.attach(buffer, 0, 0);
    surface.damage(0, 0, std.math.maxInt(i32), std.math.maxInt(i32));
    surface.commit();

    while (running) {
        if (wl_display.dispatch() != .SUCCESS) return error.DisplayDispatchError;
    }
}

fn registryListener(reg: *wl.Registry, event: wl.Registry.Event, data: *Context) void {
    switch (event) {
        .global => |g| {
            // initialize Context struct by binding to those globals
            if (std.mem.orderZ(u8, g.interface, wl.Compositor.interface.name) == .eq) {
                data.compositor = reg.bind(g.name, wl.Compositor, g.version) catch return;
            } else if (std.mem.orderZ(u8, g.interface, wl.Shm.interface.name) == .eq) {
                data.shm = reg.bind(g.name, wl.Shm, g.version) catch return;
            } else if (std.mem.orderZ(u8, g.interface, xdg.WmBase.interface.name) == .eq) {
                data.wm_base = reg.bind(g.name, xdg.WmBase, g.version) catch return;
            } else if (std.mem.orderZ(u8, g.interface, zxdg.DecorationManagerV1.interface.name) == .eq) {
                data.zxdg_decoration = reg.bind(g.name, zxdg.DecorationManagerV1, g.version) catch return;
            }
        },
        .global_remove => {},
    }
}

fn wmBaseListener(wm_base: *xdg.WmBase, event: xdg.WmBase.Event, _: *Context) void {
    switch (event) {
        .ping => |p| wm_base.pong(p.serial),
    }
}

fn xdgSurfaceListener(xdg_surface: *xdg.Surface, event: xdg.Surface.Event, surface: *wl.Surface) void {
    switch (event) {
        .configure => |configure| {
            xdg_surface.ackConfigure(configure.serial);
            surface.commit();
        },
    }
}

fn xdgToplevelListener(_: *xdg.Toplevel, event: xdg.Toplevel.Event, running: *bool) void {
    switch (event) {
        .configure => {},
        .close => running.* = false,
    }
}

fn getBuf(wl_shm: *wl.Shm) !*wl.Buffer {
    const NUM_BUFFERS = 1;
    const width = 1270;
    const height = 720;
    const stride = width * 4;
    const size = (stride * height) * NUM_BUFFERS;

    const fd = try std.posix.memfd_create("hello-wayland", 0);

    try std.posix.ftruncate(fd, size);

    const data = try std.posix.mmap(
        null,
        size,
        std.posix.PROT.READ | std.posix.PROT.WRITE,
        .{ .TYPE = .SHARED },
        fd,
        0,
    );
    defer std.posix.munmap(data);

    renderBuffer(data, width, height, stride);

    const pool = try wl_shm.createPool(fd, size);
    defer pool.destroy();

    return try pool.createBuffer(0, width, height, stride, .xrgb8888);
}

fn renderBuffer(buffer: []u8, width: u32, height: u32, stride: u32) void {
    const t = 33;
    for (0..height) |i| {
        const y: u32 = @intCast(i);
        var x: usize = 0;
        while (x < width) : (x += 2) {
            const xx: u32 = @intCast(x);

            const y0: u8 = @intCast((y + xx + t) % 255);
            const y1: u8 = @intCast((y + xx + 1 + t) % 255);
            const u: u8 = @intCast((t + y) % 255);
            const v: u8 = @intCast((xx + t) % 255);

            const base = i * stride + x * 2;
            buffer[base + 0] = y0;
            buffer[base + 1] = u;
            buffer[base + 2] = y1;
            buffer[base + 3] = v;
        }
    }
}
