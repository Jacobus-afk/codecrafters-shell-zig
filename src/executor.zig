const std = @import("std");

const builtins = @import("builtin_cmds.zig");

const Jobs = @import("job.zig").Jobs;
const Lexer = @import("lexer.zig").Lexer;
const Completions = @import("completion.zig").Completions;
const Command = @import("parser.zig").Command;
const Parser = @import("parser.zig").Parser;
const Loop = @import("system.zig").Loop;

pub fn run(
    lexer: *Lexer,
    io: std.Io,
    allocator: std.mem.Allocator,
    parser: *Parser,
    completions: *Completions,
    jobs: *Jobs,
) !Loop {
    var children = std.ArrayList(std.process.Child).empty;
    defer children.deinit(allocator);
    var child: ?std.process.Child = null;
    var prev_read_file: ?std.Io.File = null;
    const len = parser.commands.items.len;

    for (parser.commands.items, 0..) |*cmd, idx| {
        const is_last = (idx == len - 1);

        if (len == 1) {
            try cmd.file_man_stdout.open(allocator);
            try cmd.file_man_stderr.open(allocator);
        }

        defer {
            cmd.file_man_stdout.close();
            cmd.file_man_stderr.close();
        }

        switch (cmd.kind) {
            .empty => return .{ .control = .handled },
            .builtin => {
                switch (cmd.builtin_kind) {
                    .exit => return .{ .control = .exit },
                    .echo => return builtins.echo(cmd),
                    .type => return builtins.type(lexer),
                    .pwd => return builtins.pwd(lexer.ctx),
                    .cd => return builtins.cd(lexer),
                    .complete => return builtins.complete(lexer.ctx, completions, cmd),
                    .jobs => return builtins.jobs_cmd(lexer.ctx, jobs),
                    else => return .{ .control = .unknown },
                }
            },
            .executable => {
                child = try runExecutable(
                    io,
                    prev_read_file,
                    allocator,
                    cmd,
                    jobs,
                    is_last,
                );

                if (prev_read_file) |prf| {
                    prf.close(io);
                }

                if (child) |*c| {
                    if (c.stdout) |stdout| {
                        prev_read_file = stdout;
                        // have to transfer ownership of child's stdout file to prev_read_file
                        c.stdout = null;
                    } else {
                        prev_read_file = null;
                    }

                    children.append(allocator, c.*) catch |err| {
                        if (prev_read_file) |prf| {
                            prf.close(io);
                        }
                        prev_read_file = null;

                        return err;
                    };
                } else {
                    return .{ .control = .handled };
                }
            },
            .notfound => return .{ .control = .notfound },
            else => return .{ .control = .unknown },
        }
    }

    if (prev_read_file) |prf| {
        prf.close(io);
    }

    if (children.items.len > 0) {
        for (children.items) |*c| {
            _ = try c.wait(io);
        }
        return .{ .control = .handled };
    }

    return Loop{ .control = .unknown };
}

pub fn runExecutable(
    io: std.Io,
    prev_read_file: ?std.Io.File,
    allocator: std.mem.Allocator,
    cmd: *Command,
    jobs: *Jobs,
    is_last: bool,
) !?std.process.Child {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const arena_allocator = arena.allocator();

    var args_list = std.ArrayList([]const u8).empty;
    try args_list.append(arena_allocator, cmd.string);

    for (cmd.arguments.items) |argument| {
        try args_list.append(arena_allocator, argument);
        // std.debug.print("{s}\n", .{argument});
    }

    // to do this without ArrayList
    //
    // const args = [][]const u8{"-la", "/tmp"};
    // const command = []const u8{"ls"};
    // const argv = try allocator.alloc([]const u8, args.len + 1);
    // defer allocator.free(argv);
    // argv[0] = command;
    // @memcpy(argv[1..], args);

    if (cmd.background) return try runInBackground(
        io,
        arena_allocator,
        cmd,
        jobs,
        args_list,
    );

    return try runInForeground(
        io,
        prev_read_file,
        cmd,
        args_list,
        is_last,
    );
}

fn runInBackground(
    io: std.Io,
    allocator: std.mem.Allocator,
    cmd: *Command,
    jobs: *Jobs,
    args_list: std.ArrayList([]const u8),
) !?std.process.Child {
    const child = try std.process.spawn(io, .{
        .argv = args_list.items,
    });

    const job_nr = try jobs.add(child.id.?, args_list.items);

    const status = try allocator.print("[{d}] {d}\n", .{ job_nr, child.id.? });

    try cmd.file_man_stdout.write(status);

    return null;
}

fn runInForeground(
    io: std.Io,
    prev_read_file: ?std.Io.File,
    cmd: *Command,
    args_list: std.ArrayList([]const u8),
    is_last: bool,
) !std.process.Child {
    const stdout: std.process.SpawnOptions.StdIo =
        if (cmd.file_man_stdout.file) |f|
            .{ .file = f }
        else if (is_last)
            .inherit
        else
            .pipe;

    const stdin: std.process.SpawnOptions.StdIo =
        if (prev_read_file) |prf|
            .{ .file = prf }
        else
            .inherit;


    const child = try std.process.spawn(io, .{
        .argv = args_list.items,
        .stdin = stdin,
        .stdout = stdout,
        .stderr = if (cmd.file_man_stderr.file) |f| .{ .file = f } else .inherit,
    });

    return child;
}
