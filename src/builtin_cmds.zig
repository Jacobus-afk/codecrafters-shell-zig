const std = @import("std");

const sys = @import("system.zig");
const System = sys.System;
const Loop = sys.Loop;

const exe = @import("executable.zig");

const lexer = @import("lexer.zig");

pub fn cd(
    command_ctx: *lexer.Command,
    // ctx: *System,
    // args: std.ArrayList([]const u8),
) !Loop {
    const ctx = command_ctx.ctx;
    if (command_ctx.arguments.items.len != 2) {
        try ctx.stdout.print("cd: too many arguments", .{});
        return Loop{ .control = .handled };
    }
    const home = ctx.env_map.get("HOME") orelse "~";

    var path = command_ctx.arguments.items[1].string;
    if (std.mem.eql(u8, path, "~")) {
        path = home;
    }

    std.process.setCurrentPath(ctx.io, path) catch {
        try ctx.stdout.print("cd: {s}: No such file or directory\n", .{path});
    };
    return Loop{ .control = .handled };
}

pub fn pwd(
    ctx: *System,
) !Loop {
    // so both implementations use the arbitrary max_path_bytes
    // better would be to dynamically assign space based on the lenght?
    //
    // const out_buffer = try ctx.allocator.alloc(u8, std.Io.Dir.max_path_bytes);
    // defer ctx.allocator.free(out_buffer);
    // const cwd = std.Io.Dir.cwd();
    // const len = try cwd.realPath(ctx.io, out_buffer);
    // try ctx.stdout.print("{s}\n", .{out_buffer[0..len]});
    const cwd = try std.process.currentPathAlloc(ctx.io, ctx.allocator);
    defer ctx.allocator.free(cwd);
    try ctx.stdout.print("{s}\n", .{cwd});

    return Loop{
        .control = .handled,
    };
}

pub fn echo(
    ctx: *System,
    args_string: []const u8,
) !Loop {
    try ctx.stdout.print("{s}\n", .{args_string});

    return Loop{
        .control = .handled,
    };
}

pub fn @"type"(
    // ctx: *System,
    command_ctx: *lexer.Command,
    // args: std.ArrayList([]const u8),
) !Loop {
    const ctx = command_ctx.ctx;
    const path = ctx.env_map.get("PATH") orelse "";

    if (command_ctx.arguments.items.len == 0) return Loop{ .control = .handled };

    const args = command_ctx.arguments.items[1..];

    for (args) |argument| {
        const arg = argument.string;
        const cmd = std.meta.stringToEnum(lexer.BuiltinType, arg);

        if (cmd != null) {
            try ctx.stdout.print("{s} is a shell builtin\n", .{arg});
        } else {
            if (try exe.find(ctx, path, arg)) |executable| {
                defer executable.deinit();
                try ctx.stdout.print("{s} is {s}\n", .{ executable.name, executable.path });
            } else {
                try ctx.stdout.print("{s}: not found\n", .{arg});
            }
        }
    }

    return Loop{
        .control = .handled,
    };
}
