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
    var read_files = std.ArrayList(std.Io.File).empty;
    defer read_files.deinit(allocator);
    var child: ?std.process.Child = null;
    var prev_read_file: ?std.Io.File = null;
    const cmds_len = parser.commands.items.len;

    for (parser.commands.items, 0..) |*cmd, idx| {
        const is_last = (idx == cmds_len - 1);

        if (cmds_len == 1) {
            try cmd.file_man_stdout.open(allocator);
            try cmd.file_man_stderr.open(allocator);
        }

        defer {
            cmd.file_man_stdout.close();
            cmd.file_man_stderr.close();

            if (prev_read_file) |prf| {
                prf.close(io);
            }
            prev_read_file = null;
        }

        switch (cmd.kind) {
            .empty => return .{ .control = .handled },

            .builtin => {
                // var loop: Loop = undefined;

                var fds: [2]std.posix.fd_t = undefined;

                if (std.c.pipe2(&fds, .{ .CLOEXEC = true }) != 0) {
                    return error.PipeFailed;
                }

                const read_file: std.Io.File = .{
                    .handle = fds[0],
                    .flags = .{ .nonblocking = false },
                };
                // defer read_file.close(io);

                const write_file: std.Io.File = .{
                    .handle = fds[1],
                    .flags = .{ .nonblocking = false },
                };

                defer write_file.close(io);

                // TODO: refactor to use a comptime StaticStringMap and same function signature
                switch (cmd.builtin_kind) {
                    .exit => return builtins.exitCmd(completions),
                    .echo => _ = try builtins.echo(cmd, write_file, is_last),
                    .type => return builtins.typeCmd(lexer.ctx, cmd),
                    .pwd => return builtins.pwd(lexer.ctx),
                    .cd => return builtins.cd(lexer),
                    .complete => return builtins.complete(lexer.ctx, cmd, completions),
                    .jobs => return builtins.jobs_cmd(lexer.ctx, jobs),
                    .history => return builtins.historyCmd(lexer.ctx, cmd, completions),
                    else => return .{ .control = .unknown },
                }

                // child = .{
                //     .id = null,
                //     .stdin = null,
                //     .stdout = write_file,
                //     .stderr = null,
                //     .thread_handle = {},
                //     .request_resource_usage_statistics = false,
                // };
                // return loop;
                if (is_last) {
                    read_file.close(io);
                    return .{ .control = .handled };
                }
                try read_files.append(allocator, read_file);
            },

            .executable => {
                // const kids_len = children.items.len;
                // if (kids_len > 0) {
                //     // transfer ownership of child stdout to prev_read_file
                //     prev_read_file = children.items[kids_len - 1].stdout;
                //     children.items[kids_len - 1].stdout = null;
                // }
                if (read_files.pop()) |rf| {
                    prev_read_file = rf;
                }
                // std.debug.print("prev_read_file: {any}\n", .{prev_read_file});
                child = try runExecutable(
                    io,
                    prev_read_file,
                    allocator,
                    cmd,
                    jobs,
                    is_last,
                );

                if (child == null) {
                    return .{ .control = .handled };
                }
            },

            .notfound => return .{ .control = .notfound },

            else => return .{ .control = .unknown },
        }

        if (child) |*c| {
            if (c.stdout) |stdout|
                try read_files.append(allocator, stdout);
            c.*.stdout = null;
            try children.append(allocator, c.*);
            // c.stdin = null;
            // c.stderr = null;
        }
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
        // .stdin = .ignore,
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
