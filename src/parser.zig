const std = @import("std");

const exe = @import("executable.zig");
const sys = @import("system.zig");

const CommandKind = sys.CommandKind;
const BuiltinKind = sys.BuiltinKind;
const TokenKind = sys.TokenKind;

const Token = @import("lexer.zig").Token;

const Mode = enum { passthrough, redirect, append };

const FileManager = struct {
    io: std.Io,
    file: ?std.Io.File = null,
    // fd: ?std.posix.fd_t = null,
    iowriter: *std.Io.Writer,
    filepath: ?[]const u8 = null,
    mode: Mode = .passthrough,

    pub fn open(self: *FileManager, allocator: std.mem.Allocator) !void {
        const path = self.filepath orelse return;

        // std.debug.print("{any}\n", .{self.mode});

        self.file = switch (self.mode) {
            .passthrough => null,
            .redirect => try createFile(self.io, path, true),
            .append => try createAppendFile(allocator, path),
            // .redirect => redirect: {
            //     const f = try createFile(self.io, path, true);
            //
            //     const f_out = try std.posix.openat(f.handle, "", .{
            //         .ACCMODE = .WRONLY,
            //         .CREAT = true,
            //         .TRUNC = true,
            //     }, 0o644);
            //
            //     break :redirect f_out;
            // },
            // .append => append: {
            //     var f = try createFile(self.io, path, false);
            //
            //     // const f_out = try std.posix.openat(f.handle, "", .{
            //     //     .ACCMODE = .WRONLY,
            //     //     .CREAT = true,
            //     //     .APPEND = true,
            //     // }, 0o644);
            //     var out = std.Io.File.Writer.init(f, self.io, &.{});
            //     const stat = try f.stat(self.io);
            //     try out.seekTo(stat.size);
            //     try out.interface.print("piss off\n", .{});
            //     break :append f;
            // },
        };
    }

    pub fn close(self: *FileManager) void {
        if (self.file) |f| {
            f.close(self.io);
        }
    }

    pub fn write(self: *FileManager, result: []const u8) !void {
        if (self.mode == .passthrough) {
            try self.iowriter.print("{s}", .{result});
            return;
        }
        // TODO: return errors
        const path = self.filepath orelse return;

        var file: std.Io.File = undefined;

        if (self.mode == .redirect) {
            file = try createFile(self.io, path, true);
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

    fn createAppendFile(allocator: std.mem.Allocator, path: []const u8) !std.Io.File {
        const z_path = try allocator.dupeSentinel(u8, path, 0);
        defer allocator.free(z_path);

        const fd = std.c.open(
            z_path,
            .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true },
            @as(c_uint, 0o666),
        );
        if (fd < 0) return error.OpenFailed;

        return .{
            .handle = fd,
            .flags = .{ .nonblocking = false },
        };
    }

    fn createFile(io: std.Io, path: []const u8, truncate: bool) !std.Io.File {
        var file: std.Io.File = undefined;
        if (path[0] == std.fs.path.delimiter) {
            file = try std.Io.Dir.createFileAbsolute(io, path, .{ .truncate = truncate });
        } else {
            file = try std.Io.Dir.cwd().createFile(io, path, .{ .truncate = truncate });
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
        // std.debug.print("{s}\n", .{path});
        if (openFile(io, path)) |file| {
            // std.debug.print("file opened\n", .{});
            return file;
        } else |err| switch (err) {
            std.Io.File.OpenError.FileNotFound => {
                // std.debug.print("file created\n", .{});

                return try createFile(io, path, true);
            },
            else => |leftover_err| return leftover_err,
        }
    }
};

pub const Command = struct {
    io: std.Io,
    // TODO: these fieldnames could probably be better named
    // but to what?
    // TODO: take out the optionals, and rather return an error
    // instead of an empty or unknown command type
    file_man_stdout: ?FileManager = null,
    file_man_stderr: ?FileManager = null,
    arena: ?std.heap.ArenaAllocator = null,
    string: []const u8 = "",
    kind: CommandKind = .unknown,
    builtin_kind: BuiltinKind = .unknown,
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
            .file_man_stdout = FileManager{ .io = io, .iowriter = stdout },
            .file_man_stderr = FileManager{ .io = io, .iowriter = stderr },
            .arena = arena,
            .string = string,
        };

        try cmd.handleCommandPermutations(io, path);
        return cmd;
    }

    pub fn deinit(self: *Command) void {
        if (self.arena) |*arena| {
            arena.deinit();
        }
    }

    fn handleCommandPermutations(
        self: *Command,
        io: std.Io,
        path: []const u8,
    ) !void {
        const arena_allocator = self.arena.?.allocator();
        if (std.meta.stringToEnum(BuiltinKind, self.string)) |cmd_enum| {
            self.kind = .builtin;
            self.builtin_kind = cmd_enum;
            return;
        }

        if (std.mem.startsWith(u8, self.string, "./")) {
            if (try exe.find(io, arena_allocator, ".", self.string)) |cmd_path| {
                arena_allocator.free(cmd_path);
                self.kind = .executable;
                return;
            }
        }

        if (try exe.find(io, arena_allocator, path, self.string)) |cmd_path| {
            arena_allocator.free(cmd_path);
            self.kind = .executable;
            return;
        }

        self.kind = .notfound;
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

    pub fn deinit(self: *Parser) void {
        for (self.commands.items) |*cmd| {
            cmd.deinit();
        }
        self.arena.deinit();
    }

    fn buildCommands(self: *Parser, tokens: std.ArrayList(Token)) !void {
        const path = self.env_map.get("PATH") orelse "";
        const arena_allocator = self.arena.allocator();

        if (tokens.items.len == 0) {
            const cmd = Command{ .io = self.io, .kind = .empty };
            try self.commands.append(arena_allocator, cmd);
            return;
        }
        var prev_token = TokenKind.argument;

        var idx: usize = 0;
        while (idx < tokens.items.len) : (idx += 1) {
            const token = tokens.items[idx];

            switch (token.kind) {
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
                        const cmd = Command{ .io = self.io, .kind = .unknown };
                        try self.commands.append(arena_allocator, cmd);
                        return;
                    };

                    const redirections = enum { @">", @"1>", @"2>", @">>", @"1>>", @"2>>" };

                    const str_enum = std.meta.stringToEnum(redirections, token.string) orelse {
                        cmd.kind = .unknown;
                        return;
                    };

                    switch (str_enum) {
                        .@">", .@"1>" => cmd.file_man_stdout.?.mode = .redirect,
                        .@"2>" => cmd.file_man_stderr.?.mode = .redirect,
                        .@">>", .@"1>>" => cmd.file_man_stdout.?.mode = .append,
                        .@"2>>" => cmd.file_man_stderr.?.mode = .append,
                    }
                },

                .background => {
                    const cmd = self.commands.lastPtr() orelse {
                        const cmd = Command{ .io = self.io, .kind = .unknown };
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
                },
            }
            prev_token = token.kind;
        }

        for (self.commands.items) |*cmd| {
            try cmd.buildArgsString();
        }
    }

    fn handleArgument(self: *Parser, allocator: std.mem.Allocator, token: Token, prev_token: TokenKind) !bool {
        if (self.commands.lastPtr()) |cmd| {
            if (prev_token == .redirection) {
                if (cmd.file_man_stdout.?.mode != .passthrough) cmd.file_man_stdout.?.filepath = token.string;
                if (cmd.file_man_stderr.?.mode != .passthrough) cmd.file_man_stderr.?.filepath = token.string;
            } else {
                try cmd.arguments.append(allocator, token.string);
            }
            return true;
        }

        // shouldnt get here without atleast an existing Command object
        const cmd = Command{ .io = self.io, .kind = .unknown };
        try self.commands.append(allocator, cmd);
        return false;
    }
};
