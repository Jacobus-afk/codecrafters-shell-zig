const std = @import("std");

const lexer = @import("lexer.zig");
const Command = lexer.Command;

const sys = @import("system.zig");
const System = sys.System;
const Loop = sys.Loop;

const builtin_cmds = @import("builtin_cmds.zig");

pub fn main(init: std.process.Init) !void {
    var stdin_buffer: [4096]u8 = undefined;
    var stdout_file_writer = std.Io.File.stdout().writer(init.io, &.{});
    var stderr_file_writer = std.Io.File.stderr().writer(init.io, &.{});
    var stdin_reader = std.Io.File.stdin().readerStreaming(init.io, &stdin_buffer);

    var ctx: System = .{
        .stdout = &stdout_file_writer.interface,
        .stderr = &stderr_file_writer.interface,
        .stdin = &stdin_reader.interface,
        .allocator = init.gpa,
        .io = init.io,
        .env_map = init.environ_map,
    };

    while (true) {
        try ctx.stdout.print("$ ", .{});

        const command = try ctx.stdin.takeDelimiter('\n') orelse break;
        // const command = try ctx.stdin.takeDelimiterInclusive('\n');

        var command_ctx = Command.init(&ctx);
        defer command_ctx.deinit();
        try command_ctx.lexCommand(command);

        const loop = try executeCommand(&command_ctx);

        switch (loop.control) {
            .exit => break,
            .handled => continue,
            .notfound => {
                try ctx.stdout.print("{s}: command not found\n", .{command});
            },
            else => {
                try ctx.stderr.print("{s}: unknown state. shouldnt get here\n", .{command});
            },
        }
    }
}

pub fn executeCommand(
    command_ctx: *Command,
) !Loop {
    const command = command_ctx.arguments.items[0];
    switch (command.command_type) {
        .empty => return Loop{ .control = .handled },
        .builtin => {
            switch (command.builtin_type) {
                .exit => return Loop{ .control = .exit },
                .echo => return builtin_cmds.echo(command_ctx.ctx, command_ctx.args_string),
                .type => return builtin_cmds.type(command_ctx),
                .pwd => return builtin_cmds.pwd(command_ctx.ctx),
                .cd => return builtin_cmds.cd(command_ctx),
                else => return Loop{ .control = .unknown },
            }
        },
        .executable => return runExecutable(command_ctx),
        .notfound => return Loop{ .control = .notfound },
        else => return Loop{ .control = .unknown },
    }
}

pub fn runExecutable(command_ctx: *Command) !Loop {
    var arena = std.heap.ArenaAllocator.init(command_ctx.ctx.allocator);
    defer arena.deinit();
    const arena_allocator = arena.allocator();
    

    var args_list = std.ArrayList([]const u8).empty;

    for (command_ctx.arguments.items) |argument| {
        try args_list.append(arena_allocator, argument.string);
    }

    // var args = try command_ctx.args.clone(command_ctx.ctx.allocator);
    // defer args.deinit(command_ctx.ctx.allocator);
    // const i: usize = 0;
    // if (command_ctx.executable) |exe| {
    if (command_ctx.arguments.items[0].executable) |_| {
        // to do this without ArrayList
        //
        // const args = [][]const u8{"-la", "/tmp"};
        // const command = []const u8{"ls"};
        // const argv = try allocator.alloc([]const u8, args.len + 1);
        // defer allocator.free(argv);
        // argv[0] = command;
        // @memcpy(argv[1..], args);

        // try args.insert(command_ctx.ctx.allocator, i, exe.name);

        const result = try std.process.run(command_ctx.ctx.allocator, command_ctx.ctx.io, .{
            .argv = args_list.items,
        });
        defer command_ctx.ctx.allocator.free(result.stdout);
        defer command_ctx.ctx.allocator.free(result.stderr);

        try command_ctx.ctx.stdout.print("{s}", .{result.stdout});
        return Loop{ .control = .handled };
    }

    return Loop{ .control = .unknown };
}
