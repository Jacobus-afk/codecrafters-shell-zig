const std = @import("std");

const LoopControls = enum { exit, handled, unknown };

const Commands = enum { exit, echo, type };

const CommandState = struct {
    loop_control: LoopControls,
    message: ?[]const u8 = null,
};

pub fn main(init: std.process.Init) !void {
    var stdin_buffer: [4096]u8 = undefined;
    var message_buffer: [256]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &.{});
    var stdin = std.Io.File.stdin().readerStreaming(init.io, &stdin_buffer);
    var msg_writer: std.Io.Writer = .fixed(&message_buffer);

    // Suppress unused local constant error. Feel free to remove the line below.
    // try stdout.interface.print("", .{});

    while (true) {
        try stdout.interface.print("$ ", .{});

        const command = try stdin.interface.takeDelimiter('\n') orelse break;

        const command_state = try parseCommand(command, &msg_writer);

        if (command_state.message) |message| {
            try stdout.interface.print("{s}", .{message});
        }
        msg_writer.end = 0;

        switch (command_state.loop_control) {
            .exit => break,
            .handled => continue,
            .unknown => {},
        }

        // if (std.mem.eql(u8, command.?, "exit")) {
        //     break;
        // }
        //
        // if (std.mem.startsWith(u8, command.?, "echo")) {
        //     try stdout.interface.print("{s}\n", .{command.?[5..]});
        //     continue;
        // }

        try stdout.interface.print("{s}: command not found\n", .{command});
    }
}

pub fn parseCommand(command: []u8, msg_writer: *std.Io.Writer) !CommandState {
    var it = std.mem.tokenizeScalar(u8, command, ' ');

    const cmdString = it.next() orelse return CommandState{ .loop_control = .handled };

    const args = it.rest();

    const cmd = std.meta.stringToEnum(Commands, cmdString) orelse return CommandState{ .loop_control = .unknown };

    switch (cmd) {
        .exit => return CommandState{ .loop_control = .exit },
        .echo => return echoCmd(args, msg_writer),
        .type => return typeCmd(args, msg_writer),
    }
}

pub fn echoCmd(args: []const u8, msg_writer: *std.Io.Writer) !CommandState {
    const message = try make_message(msg_writer, "{s}\n", .{args});
    return CommandState{
        .loop_control = .handled,
        .message = message,
    };
}

pub fn typeCmd(args: []const u8, msg_writer: *std.Io.Writer) !CommandState {
    const cmd = std.meta.stringToEnum(Commands, args);
    var message: []const u8 = undefined;

    if (cmd != null) {
        message = try make_message(msg_writer, "{s} is a shell builtin\n", .{args});
    } else {
        message = try make_message(msg_writer, "{s}: not found\n", .{args});
    }
    return CommandState{
        .loop_control = .handled,
        .message = message,
    };
}

pub fn make_message(msg_writer: *std.Io.Writer, comptime fmt: []const u8, args: anytype) ![]const u8 {
    try msg_writer.print(fmt, args);
    return msg_writer.buffered();
}
