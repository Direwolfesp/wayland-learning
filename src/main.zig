const std = @import("std");
const builtin = @import("builtin");
const wayland = @import("wayland");

const wl = wayland.client.wl;
const ext = wayland.client.ext;

// stinky global allocator
var debug: std.heap.DebugAllocator(.{}) = .init;
const gpa = if (builtin.mode == .Debug) debug.allocator() else std.heap.c_allocator;

pub fn main() !void {
    defer if (builtin.mode == .Debug) std.debug.assert(debug.deinit() == .ok);
    const wl_display = try wl.Display.connect(null);
    const wl_registry = try wl_display.getRegistry();

    var globals: std.ArrayList(wl.Registry.Event) = try .initCapacity(gpa, 20);
    defer {
        for (globals.items) |g|
            gpa.free(std.mem.span(g.global.interface));
        globals.deinit(gpa);
    }

    wl_registry.setListener(*std.ArrayList(wl.Registry.Event), listener, &globals);
    if (wl_display.roundtrip() != .SUCCESS) return error.SetListenerFailed;

    // lets try find something
    const interface_name = "ext_workspace_manager_v1";
    const workspace = findGlobal(globals.items, interface_name) orelse {
        std.log.err("Could not find interface '{s}'\n", .{interface_name});
        return;
    };

    printGlobals(&.{workspace});

    const workspace_manager = try wl_registry.bind(
        workspace.global.name,
        ext.WorkspaceManagerV1,
        workspace.global.version,
    );
    var data: u32 = 0;
    workspace_manager.setListener(*u32, workspaceListener, &data);
    if (wl_display.roundtrip() != .SUCCESS) return error.WorkspaceManagerFailed;

    // (27) ext_session_lock_manager_v1:1
    // OOPSIE
    // const session_lock_manager = try wl_registry.bind(27, ext.SessionLockManagerV1, 1);
    // _ = try session_lock_manager.lock();
    // if (wl_display.roundtrip() != .SUCCESS) return error.SessionLockFailed;
}

fn workspaceListener(_: *ext.WorkspaceManagerV1, event: ext.WorkspaceManagerV1.Event, _: *u32) void {
    switch (event) {
        .workspace => |w| {
            std.debug.print("{}\n", .{w.workspace});
        },
        else => {},
    }
}

fn listener(_: *wl.Registry, event: wl.Registry.Event, data: *std.ArrayList(wl.Registry.Event)) void {
    if (event == .global) {
        data.append(gpa, .{
            .global = .{
                .interface = gpa.dupeZ(u8, std.mem.span(event.global.interface)) catch
                    @panic(@src().fn_name ++ ": out of memory"),
                .name = event.global.name,
                .version = event.global.version,
            },
        }) catch @panic(@src().fn_name ++ ": out of memory");
    }
}

fn findGlobal(globals: []const wl.Registry.Event, interface_name: []const u8) ?wl.Registry.Event {
    for (globals) |g| {
        if (g == .global and std.mem.eql(u8, interface_name, std.mem.span(g.global.interface)))
            return g;
    }
    return null;
}

fn printGlobals(globals: []const wl.Registry.Event) void {
    for (globals) |global_obj| {
        switch (global_obj) {
            .global => |g| std.debug.print("({d}) {s}:{d}\n", .{
                g.name,
                g.interface,
                g.version,
            }),
            .global_remove => {},
        }
    }
}
