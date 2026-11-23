const std = @import("std");
const lnoise = @import("linenoise");

const parser = @import("parser.zig");
const Parser = parser.Parser;
const Command = parser.Command;

const Lexer = @import("lexer.zig").Lexer;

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
        lnoise.linenoiseSetMultiLine(1);
        lnoise.linenoiseSetCompletionCallback(completion);
        const line = lnoise.linenoise("$ ");
        defer lnoise.free(line);
        if (line == null) break;
        if (line[0] == '\x00') continue;
        // if (line[0] != '\x00' and line[0] != '/') {
        // std.debug.print("{s}\n", .{line});
        // }

        // try ctx.stdout.print("$ ", .{});

        // const command = try ctx.stdin.takeDelimiter('\n') orelse break;
        // probably this for multiline?
        // const command = try ctx.stdin.takeDelimiterInclusive('\n');

        var lexer = try Lexer.init(&ctx, std.mem.span(line));
        defer lexer.deinit();

        // TODO: parseher, i barely know her
        var parseher = try Parser.init(
            ctx.io,
            ctx.stdout,
            ctx.stderr,
            ctx.allocator,
            ctx.env_map,
            lexer.tokens,
        );
        defer parseher.deinit();
        // std.debug.print("{any}\n", .{lexer.tokens.items});
        // std.debug.print("{any} {any}\n", .{parseher.commands.items[0].string, parseher.commands.items[0].arguments.items});
        // TODO: executor

        const loop = try executeCommand(
            &lexer,
            ctx.io,
            ctx.allocator,
            &parseher,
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

fn completion(buf: [*c]const u8, lc: [*c]lnoise.linenoiseCompletions) callconv(.c) void {
    // TODO: implement trie
    if (buf[0] != 'e') return;
    // std.debug.print("completion called! buf: {s}\n", .{buf});

    // var idx: usize = 0;
    // while (buf[idx] != '\x00') : (idx += 1) {}
    // std.debug.print("idx: {any}\n", .{idx});
    const idx = std.mem.len(buf);
    switch (idx) {
        1 => {
            lnoise.linenoiseAddCompletion(lc, "echo ");
            lnoise.linenoiseAddCompletion(lc, "exit ");
        },

        2 => {
            // std.debug.print("2 - {any}", .{buf[idx-1]});
            if (buf[idx-1] == 'c') lnoise.linenoiseAddCompletion(lc, "echo ");
            if (buf[idx-1] == 'x') lnoise.linenoiseAddCompletion(lc, "exit ");
        },

        3 => {
            if (buf[idx-1] == 'h') lnoise.linenoiseAddCompletion(lc, "echo ");
            if (buf[idx-1] == 'i') lnoise.linenoiseAddCompletion(lc, "exit ");
        },

        else => return,
    }
    // while (buf[idx] != '\x00') : (idx += 1) {}
    // if (buf[0] == 'e') {
    //     lnoise.linenoiseAddCompletion(lc, "echo");
    //     lnoise.linenoiseAddCompletion(lc, "exit");
    // }
}

pub fn executeCommand(
    lexer: *Lexer,
    io: std.Io,
    allocator: std.mem.Allocator,
    parseher: *Parser,
) !Loop {
    // TODO: handle multiple commands in the loop.. returns wont work
    for (parseher.commands.items) |*cmd| {
        switch (cmd.type) {
            .empty => return Loop{ .control = .handled },
            .builtin => {
                switch (cmd.builtin_type) {
                    .exit => return Loop{ .control = .exit },
                    .echo => return builtin_cmds.echo(cmd),
                    .type => return builtin_cmds.type(lexer),
                    .pwd => return builtin_cmds.pwd(lexer.ctx),
                    .cd => return builtin_cmds.cd(lexer),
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
    try args_list.append(allocator, exe.name);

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

    const result = try std.process.run(arena_allocator, io, .{
        .argv = args_list.items,
    });
    defer arena_allocator.free(result.stdout);
    defer arena_allocator.free(result.stderr);

    try cmd.iowriter_out.?.write(result.stdout);
    try cmd.iowriter_err.?.write(result.stderr);

    return Loop{ .control = .handled };
}
