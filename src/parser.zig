const std = @import("std");

const exe = @import("executable.zig");
const sys = @import("system.zig");

const CommandType = sys.CommandType;
const BuiltinType = sys.BuiltinType;

const Token = @import("lexer.zig").Token;

const Command = struct {
    string: []const u8 = "",
    type: CommandType = .unknown,
    builtin_type: BuiltinType = .unknown,
    executable: ?exe.Executable = null,
    arguments: std.ArrayList(Argument) = .empty,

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
            self.command_type = .executable;
            self.executable = executable;
            return;
        }

        self.command_type = .notfound;
    }

    pub fn deinit(self: *Command) void {
        if (self.executable) |*executable| {
            executable.deinit();
        }
    }
};

const Argument = struct {
    string: []const u8,
};

pub const Parser = struct {
    arena: std.heap.ArenaAllocator,
    commands: std.ArrayList(Command) = .empty,
    // tokens: std.ArrayList(Token),

    pub fn init(
        allocator: std.mem.Allocator,
        tokens: std.ArrayList(Token),
    ) !Parser {
        const arena = std.heap.ArenaAllocator.init(allocator);

        var parser = Parser{
            .arena = arena,
        };
        try parser.buildCommands(tokens);

        return parser;
    }

    fn buildCommands(self: *Parser, tokens: std.ArrayList(Token)) !void {
        const arena_allocator = self.arena.allocator();
        if (tokens.items.len == 0) {
            const command = Command{ .type = .empty };
            try self.commands.append(arena_allocator, command);
            return;
        }

        for (tokens.items) |token| {
            switch (token.type) {
                .command => {},
                .redirection => {},
                .argument => {},
            }
        }
    }

    pub fn deinit(self: *Parser) void {
        self.arena.deinit();
    }
};
