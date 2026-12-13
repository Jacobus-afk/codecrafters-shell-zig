const std = @import("std");

const Completions = @import("completion.zig").Completions;

const Lexer = @import("lexer.zig").Lexer;

const Parser = @import("parser.zig").Parser;
const Command = @import("parser.zig").Command;

const Loop = @import("system.zig").Loop;
const System = @import("system.zig").System;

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

    var completions = try Completions.init(
        ctx.io,
        ctx.allocator,
        ctx.env_map,
    );
    completions.register();
    defer completions.deinit();

    while (true) {
        const line = completions.prompt();
        defer std.c.free(line);

        if (line == null) break;
        if (line[0] == '\x00') continue;

        var lexer = try Lexer.init(&ctx, std.mem.span(line));
        defer lexer.deinit();

        // TODO: parseher, i barely know her
        var parser = try Parser.init(
            ctx.io,
            ctx.stdout,
            ctx.stderr,
            ctx.allocator,
            ctx.env_map,
            lexer.tokens,
        );
        defer parser.deinit();
        // std.debug.print("{any}\n", .{lexer.tokens.items});
        // std.debug.print("{any} {any}\n", .{parser.commands.items[0].string, parser.commands.items[0].arguments.items});
        // std.debug.print("background task {}\n", .{parser.commands.items[0].background});
        // for (parser.commands.items[0].arguments.items) |args| {
        //     std.debug.print("{s}\n", .{args});
        // }
        // TODO: executor

        const loop = try executeCommand(
            &lexer,
            ctx.io,
            ctx.allocator,
            &parser,
            &completions,
        );

        switch (loop.control) {
            .exit => break,
            .handled => continue,
            .notfound => {
                try ctx.stdout.print("{s}: command not found\n", .{line});
            },
            else => {
                try ctx.stderr.print("{s}: unknown state. shouldnt get here\n", .{line});
            },
        }
    }
}

pub fn executeCommand(
    lexer: *Lexer,
    io: std.Io,
    allocator: std.mem.Allocator,
    parser: *Parser,
    completions: *Completions,
) !Loop {
    // TODO: handle multiple commands in the loop.. returns wont work
    for (parser.commands.items) |*cmd| {
        switch (cmd.type) {
            .empty => return Loop{ .control = .handled },
            .builtin => {
                switch (cmd.builtin_type) {
                    .exit => return Loop{ .control = .exit },
                    .echo => return builtin_cmds.echo(cmd),
                    .type => return builtin_cmds.type(lexer),
                    .pwd => return builtin_cmds.pwd(lexer.ctx),
                    .cd => return builtin_cmds.cd(lexer),
                    .complete => return builtin_cmds.complete(lexer.ctx, completions, cmd),
                    .jobs => return builtin_cmds.jobs(),
                    else => return Loop{ .control = .unknown },
                }
            },
            .executable => return runExecutable(
                io,
                allocator,
                cmd,
            ),
            .notfound => return Loop{ .control = .notfound },
            else => return Loop{ .control = .unknown },
        }
    }
    return Loop{ .control = .unknown };
}

pub fn runExecutable(
    io: std.Io,
    allocator: std.mem.Allocator,
    cmd: *Command,
) !Loop {
    const exe = cmd.executable orelse return Loop{ .control = .unknown };

    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const arena_allocator = arena.allocator();

    var args_list = std.ArrayList([]const u8).empty;
    try args_list.append(arena_allocator, exe.name);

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

    if (!cmd.background) return runInForeground(
        io,
        arena_allocator,
        cmd,
        args_list,
    );

    const child = try std.process.spawn(io, .{
        .argv = args_list.items,
    });

    const status = try std.fmt.allocPrint(arena_allocator, "[1] {d}\n", .{child.id.?});

    try cmd.iowriter_out.?.write(status);

    // const result = try std.process.run(arena_allocator, io, .{
    //     .argv = args_list.items,
    // });
    // defer arena_allocator.free(result.stdout);
    // defer arena_allocator.free(result.stderr);
    //
    // try cmd.iowriter_out.?.write(result.stdout);
    // try cmd.iowriter_err.?.write(result.stderr);
    //
    return Loop{ .control = .handled };
}

fn runInForeground(io: std.Io, allocator: std.mem.Allocator, cmd: *Command, args_list: std.ArrayList(
    []const u8,
)) !Loop {
    const result = try std.process.run(allocator, io, .{
        .argv = args_list.items,
    });
    defer allocator.free(result.stdout);
    defer allocator.free(result.stderr);

    try cmd.iowriter_out.?.write(result.stdout);
    try cmd.iowriter_err.?.write(result.stderr);

    return Loop{ .control = .handled };
}
