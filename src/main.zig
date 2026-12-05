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

fn buildCommand(
    allocator: std.mem.Allocator,
    exe_cmd: []const u8,
    curent_dir: []const u8,
    space: []const u8,
) ![:0]const u8 {
    const printbuf = try allocator.alloc(u8, 64);
    return try std.mem.printSentinel(
        printbuf,
        "{s}{s}{s}",
        .{ curent_dir, exe_cmd, space },
        0,
    );
}

// NOTE: i can pass the completion state in here to handle the required steps for longest common prefix on
// multiple completions?
// TODO: error logging/handling somehow?
fn completion(
    buf: [*c]const u8,
    lc: [*c]lnoise.linenoiseCompletions,
    ls: [*c]lnoise.struct_linenoiseState,
) callconv(.c) void {
    // std.debug.print("\nls->in_completion: {any}\n", .{ls.*.in_completion});
    // TODO: implement trie or not?
    const raw_input = std.mem.span(buf);
    // std.debug.print("\nraw_input: {s}\n", .{raw_input});

    // const ls_buf = std.mem.span(ls.*.buf);
    // std.debug.print("\nls_buf: {s}*\n", .{ls_buf});

    if (raw_input.len == 0) return;
    // _ = ls;

    const arena_allocator = g_cmd_list.arena.allocator();
    var completion_list = std.ArrayList([]const u8).empty;
    var exe_names: std.ArrayList([]const u8) = undefined;
    var input: []const u8 = undefined;
    var current_dir: []const u8 = "";

    if (std.mem.startsWith(u8, raw_input, "./")) {
        exe_names = g_cmd_list.exesInCurrentDir() catch return;
        // for (exe_names.items) |exe_cmd| {
        //     std.debug.print("{s}\n", .{exe_cmd});
        // }
        current_dir = "./";
        input = raw_input[2..];
    } else {
        exe_names = g_cmd_list.exe_names;
        input = raw_input;
    }

    for (exe_names.items) |exe_cmd| {
        if (std.mem.startsWith(u8, exe_cmd, input)) {
            // var printbuf: [64]u8 = undefined;
            // const cmd_space = std.mem.printSentinel(
            //     &printbuf,
            //     "{s} ",
            //     .{exe_cmd},
            //     0,
            // ) catch return;
            completion_list.append(arena_allocator, exe_cmd) catch continue;
            // lnoise.linenoiseAddCompletion(lc, cmd_space.ptr);
        }
    }

    if (completion_list.items.len < 2) {
        if (completion_list.items.len == 1) {
            const exe_cmd = buildCommand(
                arena_allocator,
                completion_list.items[0],
                current_dir,
                " ",
            ) catch return;

            lnoise.linenoiseAddCompletion(
                lc,
                exe_cmd.ptr,
            );
        }
        return;
    }

    const first = completion_list.items[0];
    const last = completion_list.getLast();

    const len = @min(first.len, last.len);

    var idx: usize = 0;

    while (idx < len) : (idx += 1) {
        if (first[idx] != last[idx]) break;
    }
    // std.debug.print("{s}\n", .{first[0 .. idx - 1]});
    // std.debug.print("sanity check multi_completions {any}, in_completion {any}\n", .{
    //     ls.*.multi_completions,
    //     ls.*.in_completion,
    // });

    // if (ls.*.in_completion == 0) {
    //     std.debug.print("\x07", .{});
    //     // std.debug.print("{s}\n", .{first[0 .. idx - 1]});
    //     // const lcp: []const u8 = arena_allocator.dupe(u8, first[0 .. idx - 1]) catch return;
    //     const exe_cmd = buildCommand(
    //         arena_allocator,
    //         first[0..idx],
    //         current_dir,
    //         "",
    //     ) catch return;
    //     lnoise.linenoiseAddCompletion(lc, exe_cmd.ptr);
    //     // lnoise.linenoiseAddCompletion(lc, exe_cmd.ptr);
    //     return;
    // }

    const exe_cmd = buildCommand(
        arena_allocator,
        first[0..idx],
        current_dir,
        "",
    ) catch return;
    lnoise.linenoiseAddCompletion(lc, exe_cmd.ptr);

    if (ls.*.in_completion == 0) {
        std.debug.print("\x07", .{});
        return;
    }

    for (completion_list.items) |comp_item| {
        const cmp_cmd = buildCommand(
            arena_allocator,
            comp_item,
            "",
            "",
        ) catch continue;
        // std.debug.print("{s}*\n", .{exe_cmd});
        lnoise.linenoiseAddCompletion(lc, cmp_cmd.ptr);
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
