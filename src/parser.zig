const std = @import("std");

const exe = @import("executable.zig");
const sys = @import("system.zig");

const CommandType = sys.CommandType;
const BuiltinType = sys.BuiltinType;

const Token = @import("lexer.zig").Token;

pub const Command = struct {
    string: []const u8 = "",
    type: CommandType = .unknown,
    builtin_type: BuiltinType = .unknown,
    executable: ?exe.Executable = null,
    arguments: std.ArrayList([]const u8) = .empty,
    stdout: ?*std.Io.Writer = null,

    pub fn init(
        io: std.Io,
        stdout: ?*std.Io.Writer,
        allocator: std.mem.Allocator,
        path: []const u8,
        string: []const u8,
    ) !Command {
        var cmd = Command{
            .string = string,
            .stdout = stdout,
        };

        try cmd.handleCommandPermutations(io, allocator, path);
        return cmd;
    }

    fn handleCommandPermutations(
        self: *Command,
        io: std.Io,
        allocator: std.mem.Allocator,
        path: []const u8,
    ) !void {
        if (std.meta.stringToEnum(BuiltinType, self.string)) |cmd_enum| {
            self.type = .builtin;
            self.builtin_type = cmd_enum;
            return;
        }

        if (try exe.find(io, allocator, path, self.string)) |executable| {
            self.type = .executable;
            self.executable = executable;
            return;
        }

        self.type = .notfound;
    }

    pub fn deinit(self: *Command) void {
        if (self.executable) |*executable| {
            executable.deinit();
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
    arena: std.heap.ArenaAllocator,
    env_map: *std.process.Environ.Map,
    commands: std.ArrayList(Command) = .empty,

    pub fn init(
        io: std.Io,
        stdout: *std.Io.Writer,
        allocator: std.mem.Allocator,
        env_map: *std.process.Environ.Map,
        tokens: std.ArrayList(Token),
    ) !Parser {
        const arena = std.heap.ArenaAllocator.init(allocator);

        var parser = Parser{
            .io = io,
            .stdout = stdout,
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
            const cmd = Command{ .type = .empty };
            try self.commands.append(arena_allocator, cmd);
            return;
        }

        for (tokens.items) |token| {
            switch (token.type) {
                .command => {
                    const cmd = try Command.init(
                        self.io,
                        self.stdout,
                        arena_allocator,
                        path,
                        token.string,
                    );
                    try self.commands.append(arena_allocator, cmd);
                },
                .redirection => {},
                .argument => {
                    if (self.commands.lastPtr()) |cmd| {
                        try cmd.arguments.append(arena_allocator, token.string);
                    } else {
                        // shouldnt get here without atleast an existing Command object
                        const cmd = Command{ .type = .unknown };
                        try self.commands.append(arena_allocator, cmd);
                        return;
                    }
                },
            }
        }
    }

    pub fn deinit(self: *Parser) void {
        for (self.commands.items) |*cmd| {
            cmd.deinit();
        }
        self.arena.deinit();
    }
};
