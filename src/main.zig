const std = @import("std");

const LoopControls = enum { exit, handled, unknown };

const Commands = enum { exit, echo, type };

const CommandState = struct {
    loop_control: LoopControls,
};

const CommandContext = struct {
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
    stdin: *std.Io.Reader,
    gpa: std.mem.Allocator,
    io: std.Io,
};

const Executable = struct {
    gpa: std.mem.Allocator,
    name: []const u8,
    path: []const u8,

    pub fn deinit(self: Executable) void {
        self.gpa.free(self.path);
    }
};

pub fn main(init: std.process.Init) !void {
    var stdin_buffer: [4096]u8 = undefined;
    var stdout_file_writer = std.Io.File.stdout().writer(init.io, &.{});
    var stderr_file_writer = std.Io.File.stderr().writer(init.io, &.{});
    var stdin_reader = std.Io.File.stdin().readerStreaming(init.io, &stdin_buffer);

    var ctx: CommandContext = .{
        .stdout = &stdout_file_writer.interface,
        .stderr = &stderr_file_writer.interface,
        .stdin = &stdin_reader.interface,
        .gpa = init.gpa,
        .io = init.io,
    };

    const path = init.environ_map.get("PATH") orelse "";

    while (true) {
        try ctx.stdout.print("$ ", .{});

        const command = try ctx.stdin.takeDelimiter('\n') orelse break;

        const command_state = try parseCommand(&ctx, path, command);

        switch (command_state.loop_control) {
            .exit => break,
            .handled => continue,
            .unknown => {},
        }

        try ctx.stdout.print("{s}: command not found\n", .{command});
    }
}

pub fn parseCommand(
    ctx: *CommandContext,
    path: []const u8,
    command: []u8,
) !CommandState {
    var it = std.mem.tokenizeScalar(u8, command, ' ');

    const cmdString = it.next() orelse return CommandState{ .loop_control = .handled };

    const args = it.rest();

    const cmd = std.meta.stringToEnum(Commands, cmdString) orelse return CommandState{ .loop_control = .unknown };

    switch (cmd) {
        .exit => return CommandState{ .loop_control = .exit },
        .echo => return echoCmd(ctx, args),
        .type => return typeCmd(ctx, path, args),
    }
}

pub fn echoCmd(
    ctx: *CommandContext,
    args: []const u8,
) !CommandState {
    try ctx.stdout.print("{s}\n", .{args});
    return CommandState{
        .loop_control = .handled,
    };
}

pub fn typeCmd(
    ctx: *CommandContext,
    path: []const u8,
    target: []const u8,
) !CommandState {
    const cmd = std.meta.stringToEnum(Commands, target);

    if (cmd != null) {
        try ctx.stdout.print("{s} is a shell builtin\n", .{target});
    } else {
        if (try findExecutable(ctx, path, target)) |exe| {
            defer exe.deinit();
            try ctx.stdout.print("{s} is {s}\n", .{ exe.name, exe.path });
        } else {
            try ctx.stdout.print("{s}: not found\n", .{target});
        }
    }
    return CommandState{
        .loop_control = .handled,
    };
}

pub fn findExecutable(
    ctx: *CommandContext,
    path: []const u8,
    target: []const u8,
) !?Executable {
    var iter_path = std.mem.splitScalar(u8, path, ':');
    while (iter_path.next()) |dir_path| {
        const cmd_path = try std.fs.path.join(ctx.gpa, &.{ dir_path, target });
        var owned = true;
        defer if (owned) ctx.gpa.free(cmd_path);

        std.Io.Dir.accessAbsolute(ctx.io, cmd_path, .{}) catch continue;

        const dir = std.Io.Dir.openDirAbsolute(ctx.io, dir_path, .{}) catch continue;
        // get dir
        const file_stats = std.Io.Dir.statFile(dir, ctx.io, target, .{}) catch continue;

        if (file_stats.kind == .file and (@backingInt(file_stats.permissions) & 0o111) != 0) {
            owned = false;
            return .{
                .gpa = ctx.gpa,
                .name = target,
                .path = cmd_path,
            };
        }
    }
    return null;
}
