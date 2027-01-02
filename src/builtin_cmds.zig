const std = @import("std");

const exe = @import("executable.zig");
const sys = @import("system.zig");

const System = sys.System;
const Loop = sys.Loop;

const Jobs = @import("job.zig").Jobs;
const Completions = @import("completion.zig").Completions;
const Lexer = @import("lexer.zig").Lexer;
const Command = @import("parser.zig").Command;

pub fn exitCmd(completions: *Completions) !Loop {
        if (completions.env_map.get("HISTFILE")) |histfile| {
            try completions.saveHistory(histfile);
        }

    return .{ .control = .exit };
}

pub fn historyCmd(
    ctx: *System,
    cmd: *Command,
    completions: *Completions,
) !Loop {
    var arena = std.heap.ArenaAllocator.init(ctx.allocator);
    defer arena.deinit();

    const arena_allocator = arena.allocator();

    var history = try completions.getHistory(arena_allocator);
    defer arena_allocator.free(history);
    var n: usize = 0;

    var idx: usize = 0;
    const args = cmd.arguments.items;

    while (idx < args.len) : (idx += 1) {
        if (std.mem.startsWith(u8, args[idx], "-") and args[idx].len > 1) {
            switch (args[idx][1]) {
                'r' => {
                    if (args.len <= idx + 1) continue; // TODO: maybe error msg?

                    const path = args[idx + 1];
                    try completions.loadHistory(path);
                    return .{ .control = .handled };
                },

                'w' => {
                    if (args.len <= idx + 1) continue; // TODO: maybe error msg?

                    const path = args[idx + 1];
                    try completions.saveHistory(path);
                    return .{ .control = .handled };
                },

                'a' => {
                    if (args.len <= idx + 1) continue; // TODO: maybe error msg?

                    const path = args[idx + 1];
                    try completions.appendHistory(path);
                    return .{ .control = .handled };
                },

                else => continue,
            }
        } else if (std.fmt.parseInt(usize, cmd.arguments.items[0], 10) catch null) |num| {
            n = history.len - num;
            history = history[n..];
        }
    }

    for (history, n..) |entry, i| {
        const result = try std.fmt.allocPrint(arena_allocator, "    {d} {s}\n", .{ i, entry });
        defer arena_allocator.free(result);

        try cmd.file_man_stdout.write(result);
    }
    return .{ .control = .handled };
}

pub fn jobs_cmd(ctx: *System, jobs: *Jobs) !Loop {
    try jobs.updateBackgroundJobs(ctx.stdout, null);

    return .{ .control = .handled };
}

pub fn complete(
    ctx: *System,
    cmd: *Command,
    completions: *Completions,
) !Loop {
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
    stdout: std.Io.File,
    is_last: bool,
) !Loop {
    // _ = stdout;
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

    if (is_last)
        try cmd.file_man_stdout.write(cmd.args_string)
    else
        try stdout.writeStreamingAll(cmd.io, cmd.args_string);

    try cmd.file_man_stderr.write("");

    return .{ .control = .handled };
}

pub fn typeCmd(
    // lexer: *Lexer,
    ctx: *System,
    cmd: *Command,
) !Loop {
    // const ctx = lexer.ctx;
    var arena = std.heap.ArenaAllocator.init(ctx.allocator);
    defer arena.deinit();
    const arena_allocator = arena.allocator();

    const path = ctx.env_map.get("PATH") orelse "";

    // if (lexer.tokens.items.len == 0) return Loop{ .control = .handled };

    // const args = lexer.tokens.items[1..];

    // for (args) |argument| {
    for (cmd.arguments.items) |arg| {
        // const arg = argument.string;
        const cmd_string = std.meta.stringToEnum(sys.BuiltinKind, arg);

        if (cmd_string != null) {
            try ctx.stdout.print("{s} is a shell builtin\n", .{arg});
        } else {
            if (try exe.find(ctx.io, arena_allocator, path, arg)) |cmd_path| {
                defer arena_allocator.free(cmd_path);
                try ctx.stdout.print("{s} is {s}\n", .{ arg, cmd_path });
            } else {
                try ctx.stdout.print("{s}: not found\n", .{arg});
            }
        }
    }

    return Loop{
        .control = .handled,
    };
}

// fn writeStdOut(
//     cmd: *Command,
//     stdout: std.Io.File,
//     is_last: bool,
// ) void {
//     if (is_last)
//         try cmd.file_man_stdout.write(cmd.args_string)
//     else
//         try stdout.writeStreamingAll(cmd.io, cmd.args_string);
// }
