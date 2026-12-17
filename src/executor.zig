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
    // TODO: handle multiple commands in the loop.. returns wont work
    var result: bool = false;
    for (parser.commands.items) |*cmd| {
        if (cmd.file_man_stdout) |*fm_o| try fm_o.open(allocator);
        if (cmd.file_man_stderr) |*fm_e| try fm_e.open(allocator);
        defer {
            if (cmd.file_man_stdout) |*fm_o| fm_o.close();
            if (cmd.file_man_stderr) |*fm_e| fm_e.close();
        }

        switch (cmd.kind) {
            .empty => return Loop{ .control = .handled },
            .builtin => {
                switch (cmd.builtin_kind) {
                    .exit => return Loop{ .control = .exit },
                    .echo => return builtins.echo(cmd),
                    .type => return builtins.type(lexer),
                    .pwd => return builtins.pwd(lexer.ctx),
                    .cd => return builtins.cd(lexer),
                    .complete => return builtins.complete(lexer.ctx, completions, cmd),
                    .jobs => return builtins.jobs_cmd(lexer.ctx, jobs),
                    else => return Loop{ .control = .unknown },
                }
            },
            .executable => result = try runExecutable(
                io,
                allocator,
                cmd,
                jobs,
            ),
            .notfound => return Loop{ .control = .notfound },
            else => return Loop{ .control = .unknown },
        }
    }

    if (result) {
        return Loop{ .control = .handled };
    }

    return Loop{ .control = .unknown };
}

pub fn runExecutable(
    io: std.Io,
    allocator: std.mem.Allocator,
    cmd: *Command,
    jobs: *Jobs,
) !bool {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const arena_allocator = arena.allocator();

    var args_list = std.ArrayList([]const u8).empty;
    try args_list.append(arena_allocator, cmd.string);

    for (cmd.arguments.items) |argument| {
        try args_list.append(arena_allocator, argument);
    }

    // to do this without ArrayList
    //
    // const args = [][]const u8{"-la", "/tmp"};
    // const command = []const u8{"ls"};
    // const argv = try allocator.alloc([]const u8, args.len + 1);
    // defer allocator.free(argv);
    // argv[0] = command;
    // @memcpy(argv[1..], args);

    if (cmd.background) return try runInBackground(io, arena_allocator, cmd, jobs, args_list);

    return try runInForeground(io, cmd, args_list);
}

fn runInBackground(
    io: std.Io,
    allocator: std.mem.Allocator,
    cmd: *Command,
    jobs: *Jobs,
    args_list: std.ArrayList([]const u8),
) !bool {
    const child = try std.process.spawn(io, .{
        .argv = args_list.items,
    });

    const job_nr = try jobs.add(child.id.?, args_list.items);

    const status = try allocator.print("[{d}] {d}\n", .{ job_nr, child.id.? });

    try cmd.file_man_stdout.?.write(status);

    return true;
    // return Loop{ .control = .handled };
}

fn runInForeground(
    io: std.Io,
    // allocator: std.mem.Allocator,
    cmd: *Command,
    args_list: std.ArrayList([]const u8),
) !bool {
    const stdout_file_exists = if (cmd.file_man_stdout) |fm_o|
        fm_o.file != null
    else
        false;
    const stderr_file_exists = if (cmd.file_man_stderr) |fm_e|
        fm_e.file != null
    else
        false;

    // const result = try std.process.run(allocator, io, .{
    //     .argv = args_list.items,
    // });
    var child = try std.process.spawn(io, .{
        .argv = args_list.items,
        .stdout = if (stdout_file_exists) .{ .file = cmd.file_man_stdout.?.file.? } else .inherit,
        .stderr = if (stderr_file_exists) .{ .file = cmd.file_man_stderr.?.file.? } else .inherit,
    });

    _ = try child.wait(io);

    // std.debug.print("{any}\n", .{result.success()});

    // defer allocator.free(result.stdout);
    // defer allocator.free(result.stderr);
    //
    // try cmd.iowriter_out.?.write(result.stdout);
    // try cmd.iowriter_err.?.write(result.stderr);

    return true;
    // return Loop{ .control = .handled };
}
