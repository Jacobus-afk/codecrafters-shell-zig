const std = @import("std");

const LoopControls = enum { brk, cont, nop };

const Commands = enum { exit, echo, type };

pub fn main(init: std.process.Init) !void {
    var stdin_buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &.{});
    var stdin = std.Io.File.stdin().readerStreaming(init.io, &stdin_buffer);

    // Suppress unused local constant error. Feel free to remove the line below.
    try stdout.interface.print("", .{});

    while (true) {
        try stdout.interface.print("$ ", .{});

        const command = try stdin.interface.takeDelimiter('\n');

        const loopControl = try parseCommand(command, &stdout);

        switch (loopControl) {
            .brk => break,
            .cont => continue,
            .nop => {},
        }

       // if (std.mem.eql(u8, command.?, "exit")) {
        //     break;
        // }
        //
        // if (std.mem.startsWith(u8, command.?, "echo")) {
        //     try stdout.interface.print("{s}\n", .{command.?[5..]});
        //     continue;
        // }

        try stdout.interface.print("{s}: command not found\n", .{command.?});
    }
}

pub fn parseCommand(command: ?[]u8, stdout: *std.Io.File.Writer) !LoopControls {
    var it = std.mem.tokenizeScalar(u8, command.?, ' ');

    const cmdString = it.next().?;

    const args = it.rest();

    const cmd = std.meta.stringToEnum(Commands, cmdString) orelse return LoopControls.nop;

    switch (cmd) {
        .exit => return LoopControls.brk,
        .echo => return echo_cmd(args, stdout),
        .type => return type_cmd(args, stdout),
    }

}

pub fn echo_cmd(args: []const u8, stdout: *std.Io.File.Writer) !LoopControls {
    try stdout.interface.print("{s}\n", .{args});
    return LoopControls.cont;
}

pub fn type_cmd(args: []const u8, stdout: *std.Io.File.Writer) !LoopControls {
    const cmd = std.meta.stringToEnum(Commands, args);

    if (cmd != null) {
        try stdout.interface.print("{s} is a shell builtin\n", .{args});

    } else {
        try stdout.interface.print("{s}: not found\n", .{args});
    }
    return LoopControls.cont;
}
