const std = @import("std");

const exe = @import("executable.zig");
const sys = @import("system.zig");

const CommandType = sys.CommandType;
const BuiltinType = sys.BuiltinType;
const TokenType = sys.TokenType;

const Token = @import("lexer.zig").Token;

const Writer = struct {
    io: std.Io,
    iowriter: *std.Io.Writer,
    filepath: ?[]const u8 = null,
    redirected: bool = false,

    pub fn write(self: *Writer, result: []const u8) !void {
        const path = self.filepath orelse {
            try self.iowriter.print("{s}", .{result});
            return;
        };
        // TODO: return errors
        if (path.len == 0) return;

        var file: std.Io.File = undefined;
        if (path[0] == std.fs.path.delimiter) {
            file = try std.Io.Dir.createFileAbsolute(self.io, path, .{});
        } else {
            file = try std.Io.Dir.cwd().createFile(self.io, path, .{});
        }
        defer file.close(self.io);

        try file.writePositionalAll(self.io, result, 0);
    }
};

pub const Command = struct {
    io: std.Io,
    // stdout: *std.Io.Writer,
    // stderr: *std.Io.Writer,
    iowriter_out: ?Writer = null,
    iowriter_err: ?Writer = null,
    arena: ?std.heap.ArenaAllocator = null,
    string: []const u8 = "",
    type: CommandType = .unknown,
    builtin_type: BuiltinType = .unknown,
    executable: ?exe.Executable = null,
    arguments: std.ArrayList([]const u8) = .empty,
    args_string: []const u8 = "",
    // filepath: ?[]const u8 = null,
    // stdout_file: ?std.Io.File = null,
    // stdout_writer: ?std.Io.File.Writer = null,

    pub fn init(
        io: std.Io,
        stdout: *std.Io.Writer,
        stderr: *std.Io.Writer,
        allocator: std.mem.Allocator,
        path: []const u8,
        string: []const u8,
    ) !Command {
        const arena = std.heap.ArenaAllocator.init(allocator);
        var cmd = Command{
            .io = io,
            // .stdout = stdout,
            // .stderr = stderr,
            .iowriter_out = Writer{ .io = io, .iowriter = stdout },
            .iowriter_err = Writer{ .io = io, .iowriter = stderr },
            .arena = arena,
            .string = string,
        };

        try cmd.handleCommandPermutations(io, path);
        return cmd;
    }

    fn handleCommandPermutations(
        self: *Command,
        io: std.Io,
        path: []const u8,
    ) !void {
        const arena_allocator = self.arena.?.allocator();
        if (std.meta.stringToEnum(BuiltinType, self.string)) |cmd_enum| {
            self.type = .builtin;
            self.builtin_type = cmd_enum;
            return;
        }

        if (try exe.find(io, arena_allocator, path, self.string)) |executable| {
            self.type = .executable;
            self.executable = executable;
            return;
        }

        self.type = .notfound;
    }

    pub fn buildArgsString(self: *Command) !void {
        const arena_allocator = self.arena.?.allocator();
        var parsed_args_string = std.ArrayList(u8).empty;
        if (self.arguments.items.len < 1) return;

        try parsed_args_string.appendSlice(arena_allocator, self.arguments.items[0]);
        var idx: usize = 1;
        while (idx < self.arguments.items.len) : (idx += 1) {
            try parsed_args_string.append(arena_allocator, ' ');
            try parsed_args_string.appendSlice(arena_allocator, self.arguments.items[idx]);
        }
        try parsed_args_string.append(arena_allocator, '\n');

        self.args_string = try parsed_args_string.toOwnedSlice(arena_allocator);
    }

    // pub fn stdout_writer(self: *Command, result: []const u8) !void {
    //     const path = self.filepath orelse {
    //         try self.stdout.print("{s}", .{result});
    //         return;
    //     };
    //     // TODO: return errors
    //     if (path.len == 0) return;
    //
    //     var file: std.Io.File = undefined;
    //     if (path[0] == std.fs.path.delimiter) {
    //         file = try std.Io.Dir.createFileAbsolute(self.io, path, .{});
    //     } else {
    //         file = try std.Io.Dir.cwd().createFile(self.io, path, .{});
    //     }
    //     defer file.close(self.io);
    //
    //     try file.writePositionalAll(self.io, result, 0);
    // }

    pub fn deinit(self: *Command) void {
        // if (self.executable) |*executable| {
        //     executable.deinit();
        // }

        if (self.arena) |arena| {
            arena.deinit();
        }

        // if (self.stdout_file) |file| {
        //     file.close(self.io.?);
        // }
    }
};

// NOTE: maybe to extend arguments later?
// const Argument = struct {
//     string: []const u8,
// };

pub const Parser = struct {
    io: std.Io,
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
    arena: std.heap.ArenaAllocator,
    env_map: *std.process.Environ.Map,
    commands: std.ArrayList(Command) = .empty,

    pub fn init(
        io: std.Io,
        stdout: *std.Io.Writer,
        stderr: *std.Io.Writer,
        allocator: std.mem.Allocator,
        env_map: *std.process.Environ.Map,
        tokens: std.ArrayList(Token),
    ) !Parser {
        const arena = std.heap.ArenaAllocator.init(allocator);

        var parser = Parser{
            .io = io,
            .stdout = stdout,
            .stderr = stderr,
            .arena = arena,
            .env_map = env_map,
        };
        try parser.buildCommands(tokens);

        return parser;
    }

    fn buildCommands(self: *Parser, tokens: std.ArrayList(Token)) !void {
        const path = self.env_map.get("PATH") orelse "";
        const arena_allocator = self.arena.allocator();

        if (tokens.items.len == 0) {
            const cmd = Command{
                .io = self.io,
                // .stdout = self.stdout,
                // .stderr = self.stderr,
                .type = .empty,
            };
            try self.commands.append(arena_allocator, cmd);
            return;
        }
        var prev_token = TokenType.argument;

        for (tokens.items) |token| {
            switch (token.type) {
                .command => {
                    const cmd = try Command.init(
                        self.io,
                        self.stdout,
                        self.stderr,
                        arena_allocator,
                        path,
                        token.string,
                    );
                    try self.commands.append(arena_allocator, cmd);
                },

                .redirection => {
                    const cmd = self.commands.lastPtr() orelse {
                        const cmd = Command{ .io = self.io, .type = .unknown };
                        try self.commands.append(arena_allocator, cmd);
                        return;
                    };

                    if (token.string.len > 0 and token.string[0] == '2') {
                        cmd.iowriter_err.?.redirected = true;
                    } else {
                        cmd.iowriter_out.?.redirected = true;
                    }
                },

                .argument => {
                    if (self.commands.lastPtr()) |cmd| {
                        if (prev_token == .redirection) {
                            if (cmd.iowriter_out.?.redirected) cmd.iowriter_out.?.filepath = token.string;
                            if (cmd.iowriter_err.?.redirected) cmd.iowriter_err.?.filepath = token.string;
                            // cmd.filepath = token.string;
                        } else {
                            try cmd.arguments.append(arena_allocator, token.string);
                        }
                    } else {
                        // shouldnt get here without atleast an existing Command object
                        const cmd = Command{ .io = self.io, .type = .unknown };
                        try self.commands.append(arena_allocator, cmd);
                        return;
                    }
                },
            }
            prev_token = token.type;
        }

        for (self.commands.items) |*cmd| {
            try cmd.buildArgsString();
        }
    }

    pub fn deinit(self: *Parser) void {
        for (self.commands.items) |*cmd| {
            cmd.deinit();
        }
        self.arena.deinit();
    }
};

// fn updateFileDescriptor(cmd: *Command, path: []const u8) !void {
//     if (path.len == 0) return;
//     const io = cmd.io orelse return;
//     // absolute path
//     var file: std.Io.File = undefined;
//     if (path[0] == std.fs.path.delimiter) {
//         file = try std.Io.Dir.createFileAbsolute(io, path, .{});
//     } else {
//         file = try std.Io.Dir.cwd().createFile(io, path, .{});
//     }
//     var file_writer = file.writer(io, &.{});
//     cmd.*.stdout_file = file;
//     cmd.*.stdout_writer = file_writer;
//     cmd.*.stdout = &file_writer.interface;
// }
