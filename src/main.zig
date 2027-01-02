const std = @import("std");

const builtin_cmds = @import("builtin_cmds.zig");
const executor = @import("executor.zig");

const Completions = @import("completion.zig").Completions;
const Jobs = @import("job.zig").Jobs;
const Lexer = @import("lexer.zig").Lexer;
const Command = @import("parser.zig").Command;
const ExecError = @import("parser.zig").ExecError;
const Parser = @import("parser.zig").Parser;
const Loop = @import("system.zig").Loop;
const System = @import("system.zig").System;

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

    var jobs = Jobs.init(ctx.allocator);
    defer jobs.deinit();

    var completions = try Completions.init(
        ctx.io,
        ctx.allocator,
        ctx.env_map,
    );
    try completions.register();
    defer completions.deinit();

    while (true) {
        try jobs.updateBackgroundJobs(ctx.stdout, .Done);
        const line = completions.prompt();
        defer std.c.free(line);

        if (line == null) break;
        if (line[0] == '\x00') continue;

        completions.addHistory(line);

        var lexer = try Lexer.init(&ctx, std.mem.span(line));
        defer lexer.deinit();

        // TODO: parseher, i barely know her
        var parser = Parser.init(
            ctx.io,
            ctx.stdout,
            ctx.stderr,
            ctx.allocator,
            ctx.env_map,
            lexer.tokens,
        ) catch |err| {
            switch (err) {
                ExecError.CommandNotFound, ExecError.ZeroTokens => continue,
                else => return err,
            }
        };
        defer parser.deinit();
        // std.debug.print("{any}\n", .{lexer.tokens.items});
        // std.debug.print("background task {}\n", .{parser.commands.items[0].background});
        // for (parser.commands.items[0].arguments.items) |args| {
        //     std.debug.print("{s}\n", .{args});
        // }
        // TODO: executor

        const loop = try executor.run(
            &lexer,
            ctx.io,
            ctx.allocator,
            &parser,
            &completions,
            &jobs,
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
