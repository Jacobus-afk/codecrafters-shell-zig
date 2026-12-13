const std = @import("std");

const Executable = @import("executable.zig").Executable;
const sys = @import("system.zig");

const CommandType = sys.CommandType;
const BuiltinType = sys.BuiltinType;
const TokenType = sys.TokenType;

const Token = @import("lexer.zig").Token;

const Mode = enum { passthrough, redirect, append };

const Writer = struct {
    io: std.Io,
    iowriter: *std.Io.Writer,
    filepath: ?[]const u8 = null,
    mode: Mode = .passthrough,

    pub fn write(self: *Writer, result: []const u8) !void {
        if (self.mode == .passthrough) {
            try self.iowriter.print("{s}", .{result});
            return;
        }
        // TODO: return errors
        const path = self.filepath orelse return;

        var file: std.Io.File = undefined;

        if (self.mode == .redirect) {
            file = try createFile(self.io, path);
            defer file.close(self.io);

            try file.writePositionalAll(self.io, result, 0);
        }

        if (self.mode == .append) {
            file = try appendFile(self.io, path);
            defer file.close(self.io);
            const length = try file.length(self.io);

            try file.writePositionalAll(self.io, result, length);
        }

        // TODO: return error? shouldnt get here
    }

    fn createFile(io: std.Io, path: []const u8) !std.Io.File {
        var file: std.Io.File = undefined;
        if (path[0] == std.fs.path.delimiter) {
            file = try std.Io.Dir.createFileAbsolute(io, path, .{});
        } else {
            file = try std.Io.Dir.cwd().createFile(io, path, .{});
        }
        return file;
    }

    fn openFile(io: std.Io, path: []const u8) !std.Io.File {
        var file: std.Io.File = undefined;
        if (path[0] == std.fs.path.delimiter) {
            file = try std.Io.Dir.openFileAbsolute(io, path, .{ .mode = .write_only });
        } else {
            file = try std.Io.Dir.cwd().openFile(io, path, .{ .mode = .write_only });
        }
        return file;
    }

    fn appendFile(io: std.Io, path: []const u8) !std.Io.File {
        if (openFile(io, path)) |file| {
            return file;
        } else |err| switch (err) {
            std.Io.File.OpenError.FileNotFound => {
                return try createFile(io, path);
            },
            else => |leftover_err| return leftover_err,
        }
    }
};

pub const Command = struct {
    io: std.Io,
    // TODO: these fieldnames could probably be better named
    // but to what?
    iowriter_out: ?Writer = null,
    iowriter_err: ?Writer = null,
    arena: ?std.heap.ArenaAllocator = null,
    string: []const u8 = "",
    type: CommandType = .unknown,
    builtin_type: BuiltinType = .unknown,
    executable: ?Executable = null,
    arguments: std.ArrayList([]const u8) = .empty,
    args_string: []const u8 = "",
    background: bool = false,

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

        if (try Executable.find(io, arena_allocator, path, self.string)) |executable| {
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

    pub fn deinit(self: *Command) void {
        if (self.arena) |*arena| {
            arena.deinit();
        }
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
            const cmd = Command{ .io = self.io, .type = .empty };
            try self.commands.append(arena_allocator, cmd);
            return;
        }
        var prev_token = TokenType.argument;

        // for (tokens.items) |token| {
        var idx: usize = 0;
        while (idx < tokens.items.len) : (idx += 1) {
            const token = tokens.items[idx];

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

                    const redirections = enum { @">", @"1>", @"2>", @">>", @"1>>", @"2>>" };

                    const str_enum = std.meta.stringToEnum(redirections, token.string) orelse {
                        cmd.type = .unknown;
                        return;
                    };

                    switch (str_enum) {
                        .@">", .@"1>" => cmd.iowriter_out.?.mode = .redirect,
                        .@"2>" => cmd.iowriter_err.?.mode = .redirect,
                        .@">>", .@"1>>" => cmd.iowriter_out.?.mode = .append,
                        .@"2>>" => cmd.iowriter_err.?.mode = .append,
                    }
                },

                .background => {
                    const cmd = self.commands.lastPtr() orelse {
                        const cmd = Command{ .io = self.io, .type = .unknown };
                        try self.commands.append(arena_allocator, cmd);
                        return;
                    };

                    // can add logic here if i have to handle redirects, pipes..
                    // can a background command be piped?
                    if (idx + 1 == tokens.items.len) {
                        cmd.background = true;
                    } else if (!try self.handleArgument(
                        arena_allocator,
                        token,
                        prev_token,
                    )) return;
                },

                .argument => {
                    if (!try self.handleArgument(
                        arena_allocator,
                        token,
                        prev_token,
                    )) return;
                    // if (self.commands.lastPtr()) |cmd| {
                    //     if (prev_token == .redirection) {
                    //         if (cmd.iowriter_out.?.mode != .passthrough) cmd.iowriter_out.?.filepath = token.string;
                    //         if (cmd.iowriter_err.?.mode != .passthrough) cmd.iowriter_err.?.filepath = token.string;
                    //     } else {
                    //         try cmd.arguments.append(arena_allocator, token.string);
                    //     }
                    // } else {
                    //     // shouldnt get here without atleast an existing Command object
                    //     const cmd = Command{ .io = self.io, .type = .unknown };
                    //     try self.commands.append(arena_allocator, cmd);
                    //     return;
                    // }
                },
            }
            prev_token = token.type;
        }

        for (self.commands.items) |*cmd| {
            try cmd.buildArgsString();
        }
    }

    fn handleArgument(self: *Parser, allocator: std.mem.Allocator, token: Token, prev_token: TokenType) !bool {
        if (self.commands.lastPtr()) |cmd| {
            if (prev_token == .redirection) {
                if (cmd.iowriter_out.?.mode != .passthrough) cmd.iowriter_out.?.filepath = token.string;
                if (cmd.iowriter_err.?.mode != .passthrough) cmd.iowriter_err.?.filepath = token.string;
            } else {
                try cmd.arguments.append(allocator, token.string);
            }
            return true;
        }

        // shouldnt get here without atleast an existing Command object
        const cmd = Command{ .io = self.io, .type = .unknown };
        try self.commands.append(allocator, cmd);
        return false;
    }

    pub fn deinit(self: *Parser) void {
        for (self.commands.items) |*cmd| {
            cmd.deinit();
        }
        self.arena.deinit();
    }
};
