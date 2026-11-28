const std = @import("std");
const lnoise = @import("linenoise");

const sys = @import("system.zig");
const System = sys.System;
const Loop = sys.Loop;

const ExecutableList = @import("executable.zig").ExecutableList;

const Lexer = @import("lexer.zig").Lexer;

const parser = @import("parser.zig");
const Parser = parser.Parser;
const Command = parser.Command;

const builtin_cmds = @import("builtin_cmds.zig");

var g_exe_list: *ExecutableList = undefined;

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

    // TODO: make this a set with the builtins, so that we can get rid of duplicates
    // sort alphabetically
    var exe_list = try ExecutableList.init(
        ctx.io,
        ctx.allocator,
        ctx.env_map.get("PATH") orelse "",
    );
    // for (exe_list.names.items) |name| {
    //     std.debug.print("{s}\n", .{name});
    // }
    defer exe_list.deinit();
    g_exe_list = &exe_list;

    lnoise.linenoiseSetMultiLine(1);
    lnoise.linenoiseSetCompletionCallback(completion);

    while (true) {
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
    // TODO: implement trie or not?

    const input = std.mem.span(buf);
    if (input.len == 0) return;

    // inline for (comptime std.enums.values(sys.BuiltinType)) |cmd| {
    //     if (std.mem.startsWith(u8, cmd.name(), input)) {
    //         var printbuf: [64]u8 = undefined;
    //         const cmd_space = std.mem.printSentinel(
    //             &printbuf,
    //             "{s} ",
    //             .{cmd.name()},
    //             0,
    //         ) catch return;
    //         lnoise.linenoiseAddCompletion(lc, cmd_space.ptr);
    //         // std.debug.print("sanity_check builtin, lc len: {d}\n", .{lc.*.len});
    //     }
    // }

    for (g_exe_list.names.items) |exe_cmd| {
        if (std.mem.startsWith(u8, exe_cmd, input)) {
            var printbuf: [64]u8 = undefined;
            const cmd_space = std.mem.printSentinel(
                &printbuf,
                "{s} ",
                .{exe_cmd},
                0,
            ) catch return;
            lnoise.linenoiseAddCompletion(lc, cmd_space.ptr);
            // std.debug.print("sanity_check exe, lc len: {d}\n", .{lc.*.len});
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
