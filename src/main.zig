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
    const wl_registry = try wl_display.getRegistry();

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

    const surface = try compositor.createSurface();
    defer surface.destroy();

    const xdg_surface = try wm_base.getXdgSurface(surface);
    defer xdg_surface.destroy();

    const xdg_toplevel = try xdg_surface.getToplevel();
    defer xdg_toplevel.destroy();

    const decoration_toplevel = try zxdg_decoration.getToplevelDecoration(xdg_toplevel);
    defer decoration_toplevel.destroy();

    decoration_toplevel.setMode(.server_side);
    surface.commit();

    var running = true;
    xdg_surface.setListener(*wl.Surface, xdgSurfaceListener, surface);
    xdg_toplevel.setListener(*bool, xdgToplevelListener, &running);

    surface.commit();
    if (wl_display.dispatch() != .SUCCESS) return error.BLEH;

    surface.attach(try getBuf(ctx), 0, 0);
    surface.commit();

    while (running) {
        if (wl_display.dispatch() != .SUCCESS) return error.SHIT;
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

fn getBuf(ctx: Context) !*wl.Buffer {
    const width = 1270;
    const height = 720;
    const stride = width * 4;
    const size = stride * height;

    const fd = try std.posix.memfd_create("hello-zig-wayland", 0);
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

    var i: u32 = 0;
    var j: u32 = 0;
    while (i + 4 < data.len) : (i += 4) {
        if (j & 2 == 0) {
            data[i .. i + 4][0..4].* = .{ 0xff, 0x00, 0x00, 0xff };
        } else {
            data[i .. i + 4][0..4].* = .{ 0x00, 0xff, 0x00, 0xff };
        }
        j += 1;
    }

    const pool = try ctx.shm.?.createPool(fd, size);
    defer pool.destroy();
    return try pool.createBuffer(0, width, height, stride, .argb8888);
}
