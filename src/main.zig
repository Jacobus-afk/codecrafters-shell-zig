const std = @import("std");
const lnoise = @import("linenoise");

const sys = @import("system.zig");
const System = sys.System;
const Loop = sys.Loop;

const CommandList = @import("executable.zig").CommandList;

const Lexer = @import("lexer.zig").Lexer;

const parser = @import("parser.zig");
const Parser = parser.Parser;
const Command = parser.Command;

const builtin_cmds = @import("builtin_cmds.zig");

var g_cmd_list: *CommandList = undefined;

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

    var cmd_list = try CommandList.init(
        ctx.io,
        ctx.allocator,
        ctx.env_map.get("PATH") orelse "",
    );
    // for (exe_list.names.items) |name| {
    //     std.debug.print("{s}\n", .{name});
    // }
    defer cmd_list.deinit();
    g_cmd_list = &cmd_list;

    lnoise.linenoiseSetMultiLine(1);
    lnoise.linenoiseSetCompletionCallback(completion);

    while (true) {
        const line = lnoise.linenoise("$ ");
        defer lnoise.free(line);
        if (line == null) break;
        if (line[0] == '\x00') continue;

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
    // TODO: implement trie or not?

    const raw_input = std.mem.span(buf);
    if (raw_input.len == 0) return;

    const exe_names = g_cmd_list.chooseCurrentDirOrPath(raw_input) catch return;
    // for (exe_names.items) |exe_cmd| {
    //     std.debug.print("{s}\n", .{exe_cmd});
    // }

    const input = if (std.mem.startsWith(u8, raw_input, "./")) raw_input[2..] else raw_input;

    for (exe_names.items) |exe_cmd| {
        if (std.mem.startsWith(u8, exe_cmd, input)) {
            var printbuf: [64]u8 = undefined;
            const cmd_space = std.mem.printSentinel(
                &printbuf,
                "{s} ",
                .{exe_cmd},
                0,
            ) catch return;
            lnoise.linenoiseAddCompletion(lc, cmd_space.ptr);
        }
    }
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

    const result = try std.process.run(arena_allocator, io, .{
        .argv = args_list.items,
    });
    defer arena_allocator.free(result.stdout);
    defer arena_allocator.free(result.stderr);

    try cmd.iowriter_out.?.write(result.stdout);
    try cmd.iowriter_err.?.write(result.stderr);

    return Loop{ .control = .handled };
}
