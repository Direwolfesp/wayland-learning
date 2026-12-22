//! 1. Bind to wl_compositor and use it to create a wl_surface.
//! 2. Bind to xdg_wm_base and use it to create an xdg_surface with your wl_surface.
//! 3. Create an xdg_toplevel from the xdg_surface with xdg_surface.get_toplevel.
//! 4. Configure a listener for the xdg_surface and await the configure event.
//! 5. Bind to the buffer allocation mechanism of your choosing (such as wl_shm)
//!    and allocate a shared buffer, then render your content to it.
//! 6. Use wl_surface.attach to attach the wl_buffer to the wl_surface.
//! 7. Use xdg_surface.ack_configure, passing it the serial from configure,
//!    acknowledging that you have prepared a suitable frame.
//! 8. Send a wl_surface.commit request.

const std = @import("std");
const builtin = @import("builtin");

const wayland = @import("wayland");
const wl = wayland.client.wl;
const ext = wayland.client.ext;
const xdg = wayland.client.xdg;
const zxdg = wayland.client.zxdg;

const Context = struct {
    // globals
    display: ?*wl.Display = null,
    registry: ?*wl.Registry = null,
    shm: ?*wl.Shm = null,
    compositor: ?*wl.Compositor = null,
    wm_base: ?*xdg.WmBase = null,
    seat: ?*wl.Seat = null,
    data_control_manager: ?*ext.DataControlManagerV1 = null,

    // objects
    surface: ?*wl.Surface = null,
    xdg_surface: ?*xdg.Surface = null,
    xdg_toplevel: ?*xdg.Toplevel = null,
    wl_pointer: ?*wl.Pointer = null,
    wl_keyboard: ?*wl.Keyboard = null,
};

pub fn main(init: std.process.Init) !void {
    const io = init.io;

    var client_context: Context = .{};
    const wl_display = try wl.Display.connect(null);
    defer wl_display.disconnect();

    const wl_registry = try wl_display.getRegistry();
    defer wl_registry.destroy();

    client_context.display = wl_display;
    client_context.registry = wl_registry;

    // set a registry listener to bind to all desired globals
    wl_registry.setListener(*Context, registryListener, &client_context);
    if (wl_display.roundtrip() != .SUCCESS) return error.SetListenerFailed;

    // unpack all the optionals
    const compositor: *wl.Compositor = client_context.compositor orelse return error.NoWlCompositor;
    defer compositor.destroy();

    const wm_base: *xdg.WmBase = client_context.wm_base orelse return error.NoXdgWmBase;
    defer wm_base.destroy();
    // set listener to confirm ping events. (avoids having an 'unresponsive' window)
    wm_base.setListener(*Context, wmBaseListener, &client_context);

    const shm: *wl.Shm = client_context.shm orelse return error.NoWlShm;
    defer shm.destroy();

    // grab global seat, and registers the announces keyboard and pointer
    const wl_seat: *wl.Seat = client_context.seat orelse return error.NoWlSeat;
    defer wl_seat.destroy();
    wl_seat.setListener(*Context, wlSeatListener, &client_context);

    const data_control: *ext.DataControlManagerV1 = client_context.data_control_manager orelse
        return error.NoClipboardSupport;
    defer data_control.destroy();

    const data_device: *ext.DataControlDeviceV1 = try data_control.getDataDevice(wl_seat);
    data_device.setListener(*Context, dataDeviceListener, &client_context);

    // poors man wl-copy
    const data_source: *ext.DataControlSourceV1 = try data_control.createDataSource();
    data_source.setListener(*Context, dataSourceListener, &client_context);
    data_source.offer("text/plain");
    data_device.setSelection(data_source);

    // ask the compositor for a surface
    const surface: *wl.Surface = try compositor.createSurface();
    defer surface.destroy();

    // xdg_surface will provide our desired role
    const xdg_surface = try wm_base.getXdgSurface(surface);
    defer xdg_surface.destroy();

    // create the role that will be given to our wl_surface
    const xdg_toplevel = try xdg_surface.getToplevel();
    defer xdg_toplevel.destroy();

    client_context.surface = surface;
    client_context.xdg_surface = xdg_surface;
    client_context.xdg_toplevel = xdg_toplevel;

    // configure our toplevel window
    var running = true;
    xdg_toplevel.setTitle("Dire's Window");
    xdg_toplevel.setAppId("org.freedesktop.Bleh");
    xdg_toplevel.setListener(*bool, xdgToplevelListener, &running);

    xdg_surface.setListener(*Context, xdgSurfaceListener, &client_context);
    surface.commit();

    if (wl_display.dispatch() != .SUCCESS) return error.XdgListenerDispatchError;

    const buffer = try drawFrame(shm);
    buffer.setListener(*anyopaque, wlBufferListener, &.{});
    surface.attach(buffer, 0, 0);
    surface.damage(0, 0, std.math.maxInt(i32), std.math.maxInt(i32));
    surface.commit();

    // change title interactively
    var stdin_buf: [1024]u8 = undefined;
    var stdin = std.Io.File.stdin().reader(io, &stdin_buf);
    try spawnTitleChanger(&stdin.interface, &client_context);

    // unpack pointer and keyboard
    const wl_pointer = client_context.wl_pointer orelse return error.MissingPointer;
    defer wl_pointer.destroy();
    const wl_keyboard = client_context.wl_keyboard orelse return error.MissingKeyboard;
    defer wl_keyboard.destroy();

    // process pointer and keyboard events
    wl_pointer.setListener(*anyopaque, pointerListener, &.{});
    wl_keyboard.setListener(*anyopaque, keyboardListener, &.{});

    while (running) {
        if (wl_display.dispatch() != .SUCCESS) return error.DisplayDispatchError;
    }
}

/// change title interactively
fn spawnTitleChanger(stdin: *std.Io.Reader, client_context: *Context) !void {
    _ = try std.Thread.spawn(.{}, changeTitle, .{
        stdin,
        client_context.xdg_toplevel orelse return error.MissingToplevel,
        client_context.surface orelse return error.MissingSurface,
    });
}

fn changeTitle(source: *std.Io.Reader, toplevel: *xdg.Toplevel, surface: *wl.Surface) void {
    while (true) {
        std.debug.print("Enter window title> ", .{});
        if (source.takeDelimiterInclusive('\n')) |line| {
            line[line.len - 1] = 0x00;
            toplevel.setTitle(@ptrCast(line));
            surface.commit();
        } else |err| {
            std.log.err("{t}", .{err});
            break;
        }
    }
}

/// This is sent by the compositor when the buffer is no longer needed
fn wlBufferListener(buffer: *wl.Buffer, event: wl.Buffer.Event, _: *anyopaque) void {
    switch (event) {
        .release => {
            std.log.debug("Destroying buffer", .{});
            buffer.destroy();
        },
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
            } else if (std.mem.orderZ(u8, g.interface, wl.Seat.interface.name) == .eq) {
                data.seat = reg.bind(g.name, wl.Seat, g.version) catch return;
            } else if (std.mem.orderZ(u8, g.interface, ext.DataControlManagerV1.interface.name) == .eq) {
                data.data_control_manager = reg.bind(g.name, ext.DataControlManagerV1, g.version) catch return;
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

fn xdgSurfaceListener(xdg_surface: *xdg.Surface, event: xdg.Surface.Event, ctx: *Context) void {
    switch (event) {
        .configure => |configure| {
            xdg_surface.ackConfigure(configure.serial);
            if (ctx.surface) |surface| surface.commit();
        },
    }
}

fn xdgToplevelListener(_: *xdg.Toplevel, event: xdg.Toplevel.Event, running: *bool) void {
    switch (event) {
        .configure => |conf| {
            std.log.debug("Resized to x={d}, y={d}, data={any}", .{
                conf.width,
                conf.height,
                conf.states.slice(u32),
            });
        },
        .close => {
            std.log.debug("Closing window, Bye :3", .{});
            running.* = false;
        },
    }
}

fn drawFrame(wl_shm: *wl.Shm) !*wl.Buffer {
    const NUM_BUFFERS = 1;
    const width = 1270;
    const height = 720;
    const stride = width * 4;
    const size = (stride * height) * NUM_BUFFERS;

    const fd = try std.posix.memfd_create("hello-wayland", 0);

    if (std.os.linux.errno(std.os.linux.ftruncate(fd, size)) != .SUCCESS) {
        return error.TruncateFailed;
    }

    const data = try std.posix.mmap(
        null,
        size,
        .{ .READ = true, .WRITE = true },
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

fn wlSeatListener(wl_seat: *wl.Seat, event: wl.Seat.Event, ctx: *Context) void {
    switch (event) {
        .capabilities => |cap| {
            if (cap.capabilities.pointer) {
                ctx.wl_pointer = wl_seat.getPointer() catch unreachable;
            }
            if (cap.capabilities.keyboard) {
                ctx.wl_keyboard = wl_seat.getKeyboard() catch unreachable;
            }
        },
        .name => |n| {
            std.log.debug("wl_seat name: {s}", .{n.name});
        },
    }
}

fn pointerListener(wl_pointer: *wl.Pointer, event: wl.Pointer.Event, _: *anyopaque) void {
    _ = wl_pointer;
    switch (event) {
        .enter => {
            std.log.info("Entering window focus", .{});
        },
        .leave => {
            std.log.info("Leaving window focus", .{});
        },
        .motion => |m| {
            std.log.info("Mouse pos: {d}x{d}", .{
                m.surface_x.toInt(),
                m.surface_x.toInt(),
            });
        },
        else => {},
    }
}

fn keyboardListener(wl_keyboard: *wl.Keyboard, event: wl.Keyboard.Event, _: *anyopaque) void {
    _ = wl_keyboard;
    switch (event) {
        else => {
            // they seem not trivial to process
        },
    }
}

fn dataDeviceListener(
    ext_data_device: *ext.DataControlDeviceV1,
    event: ext.DataControlDeviceV1.Event,
    _: *Context,
) void {
    switch (event) {
        .data_offer => {},
        .finished => {
            ext_data_device.destroy();
        },
        .primary_selection => {},
        .selection => {},
    }
}

fn dataSourceListener(
    ext_data_source: *ext.DataControlSourceV1,
    event: ext.DataControlSourceV1.Event,
    _: *Context,
) void {
    switch (event) {
        .cancelled => ext_data_source.destroy(),
        .send => |send| {
            if (std.mem.orderZ(u8, send.mime_type, "text/plain") == .eq) {
                std.log.info("Sending text...", .{});
                const msg = "Hola esto es un mensaje";
                if (std.c.errno(std.c.write(send.fd, msg, msg.len)) != .SUCCESS) {
                    std.log.err("error writing data to clipboard", .{});
                }
            }
        },
    }
}
