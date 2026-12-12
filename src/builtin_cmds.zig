const std = @import("std");

const sys = @import("system.zig");
const System = sys.System;
const Loop = sys.Loop;

const Completions = @import("completion.zig").Completions;

const Command = @import("parser.zig").Command;

const Executable = @import("executable.zig").Executable;

const Lexer = @import("lexer.zig").Lexer;

pub fn jobs() !Loop {
    return .{ .control = .handled };
}

pub fn complete(ctx: *System, completions: *Completions, cmd: *Command) !Loop {
    if (cmd.arguments.items.len == 0) {
        return Loop{ .control = .handled };
    }

    const arena_allocator = completions.arena.allocator();

    var idx: usize = 0;
    const args = cmd.arguments.items;

    while (idx < args.len) : (idx += 1) {
        if (std.mem.startsWith(u8, args[idx], "-") and args[idx].len > 1) {
            switch (args[idx][1]) {
                'p' => {
                    if (args.len <= idx + 1) continue; // TODO: maybe error msg?

                    const name = args[idx + 1];

                    if (completions.registered.get(name)) |path| {
                        try ctx.stdout.print("complete -C '{s}' {s}\n", .{ path, name });
                    } else {
                        try ctx.stdout.print("complete: {s}: no completion specification\n", .{name});
                        // cmd.iowriter_out.?.write("")
                    }
                    idx += 1;
                },
                'C' => {
                    if (args.len <= idx + 2) continue; // TODO: maybe error msg?

                    // const path_tmp = args[idx + 1];
                    // const path_buf = try arena_allocator.alloc(u8, path_tmp + 2);
                    // const path = try std.mem.print(path_buf, "'{s}'", .{path_tmp});
                    const path = try arena_allocator.dupe(u8, args[idx + 1]);
                    const name = try arena_allocator.dupe(u8, args[idx + 2]);
                    try completions.registered.put(name, path);

                    idx += 2;
                },
                'r' => {
                    if (args.len <= idx + 1) continue; // TODO: maybe error msg?

                    _ = completions.registered.remove(args[idx + 1]);
                    idx += 1;
                },
                else => continue,
            }
        }
    }
    return Loop{ .control = .handled };
}

pub fn cd(
    lexer: *Lexer,
) !Loop {
    const ctx = lexer.ctx;
    if (lexer.tokens.items.len != 2) {
        try ctx.stdout.print("cd: too many arguments", .{});
        return Loop{ .control = .handled };
    }
    const home = ctx.env_map.get("HOME") orelse "~";

    var path = lexer.tokens.items[1].string;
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
    // better would be to dynamically assign space based on the length?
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
    cmd: *Command,
) !Loop {
    // if (cmd.arguments.items.len < 1) {
    //     return .{ .control = .handled };
    // }
    // try cmd.stdout.print("{s}", .{cmd.arguments.items[0]});
    //
    // var idx: usize = 1;
    // while (idx < cmd.arguments.items.len) : (idx += 1) {
    //     try cmd.stdout.print(" ", .{});
    //     try cmd.stdout.print("{s}", .{cmd.arguments.items[idx]});
    // }
    //
    // try cmd.stdout.print("\n", .{});

    try cmd.iowriter_out.?.write(cmd.args_string);
    try cmd.iowriter_err.?.write("");

    return .{ .control = .handled };
}

pub fn @"type"(
    lexer: *Lexer,
) !Loop {
    const ctx = lexer.ctx;
    var arena = std.heap.ArenaAllocator.init(ctx.allocator);
    defer arena.deinit();
    const arena_allocator = arena.allocator();

    const path = ctx.env_map.get("PATH") orelse "";

    if (lexer.tokens.items.len == 0) return Loop{ .control = .handled };

    const args = lexer.tokens.items[1..];

    for (args) |argument| {
        const arg = argument.string;
        const cmd = std.meta.stringToEnum(sys.BuiltinType, arg);

        if (cmd != null) {
            try ctx.stdout.print("{s} is a shell builtin\n", .{arg});
        } else {
            if (try Executable.find(ctx.io, arena_allocator, path, arg)) |executable| {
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
