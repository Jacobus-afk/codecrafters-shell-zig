const std = @import("std");

const sys = @import("system.zig");
const exe = @import("executable.zig");

const BuiltinType = sys.BuiltinType;
const CommandType = sys.CommandType;
const TokenType = sys.TokenType;

const ArgState = enum { single_quoted, double_quoted, separator, normal, escaped };

pub const Token = struct {
    @"type": TokenType = .argument,
    command_type: CommandType = .unknown,
    builtin_type: BuiltinType = .unknown,
    executable: ?exe.Executable = null,
    string: []const u8 = "",

    fn handleCommandPermutations(self: *Token, ctx: *sys.System, path: []const u8) !void {
        if (std.meta.stringToEnum(BuiltinType, self.string)) |cmd_enum| {
            self.command_type = .builtin;
            self.builtin_type = cmd_enum;
            return;
        }

        if (try exe.find(ctx.io, ctx.allocator, path, self.string)) |executable| {
            self.command_type = .executable;
            self.executable = executable;
            return;
        }

        self.command_type = .notfound;
    }

    pub fn deinit(self: *Token) void {
        if (self.executable) |*executable| {
            executable.deinit();
        }
    }
};

pub const Lexer = struct {
    ctx: *sys.System,
    arena: std.heap.ArenaAllocator,
    args_string: []const u8 = "",
    tokens: std.ArrayList(Token) = .empty,

    pub fn init(
        ctx: *sys.System,
        command: []const u8,
    ) !Lexer {
        const arena = std.heap.ArenaAllocator.init(ctx.allocator);

        var analyzer = Lexer{
            .ctx = ctx,
            .arena = arena,
        };

        errdefer analyzer.arena.deinit();

        try analyzer.convertToTokens(command);

        return analyzer;
    }

    fn convertToTokens(
        self: *Lexer,
        command: []const u8,
    ) !void {
        const arena_allocator = self.arena.allocator();

        const path = self.ctx.env_map.get("PATH") orelse "";

        if (command.len == 0) {
            const cmd_arg = Token{
                .@"type" = .command,
                .command_type = .empty,
            };

            try self.tokens.append(arena_allocator, cmd_arg);
            return;
        }

        var parsed_arg = std.ArrayList(u8).empty;

        var arg_state = ArgState.normal;
        var prev_arg_state = ArgState.normal;

        for (command) |char| {
            const resp = updateArgState(char, &arg_state, &prev_arg_state);
            if (resp.skip_character) continue;

            if (arg_state == .separator) {
                var arg = Token{
                    .string = try parsed_arg.toOwnedSlice(arena_allocator),
                };

                if (self.tokens.items.len == 0) {
                    try arg.handleCommandPermutations(self.ctx, path);
                }
                try self.tokens.append(arena_allocator, arg);

            } else {
                try parsed_arg.append(arena_allocator, char);
            }
        }

        if (parsed_arg.items.len > 0) {
            var arg = Token{
                .string = try parsed_arg.toOwnedSlice(arena_allocator),
            };
            if (self.tokens.items.len == 0) {
                try arg.handleCommandPermutations(self.ctx, path);
            }

            try self.tokens.append(arena_allocator, arg);
        }

        try buildArgsString(self, arena_allocator);
    }

    fn buildArgsString(self: *Lexer, arena_allocator: std.mem.Allocator) !void {
        var parsed_args_string = std.ArrayList(u8).empty;
        if (self.tokens.items.len < 2) return;

        try parsed_args_string.appendSlice(arena_allocator, self.tokens.items[1].string);
        var idx: usize = 2;
        while (idx < self.tokens.items.len) : (idx += 1) {
            try parsed_args_string.append(arena_allocator, ' ');
            try parsed_args_string.appendSlice(arena_allocator, self.tokens.items[idx].string);
        }

        self.args_string = try parsed_args_string.toOwnedSlice(arena_allocator);
    }

    fn updateArgState(char: u8, arg_state: *ArgState, prev_arg_state: *ArgState) struct { skip_character: bool } {
        if (arg_state.* == .escaped) {
            if (prev_arg_state.* == .separator) {
                arg_state.* = .normal;
            } else arg_state.* = prev_arg_state.*;

            return .{ .skip_character = false };
        }
        switch (char) {
            '\\' => {
                if (arg_state.* == .single_quoted) return .{ .skip_character = false };

                prev_arg_state.* = arg_state.*;
                arg_state.* = .escaped;
                return .{ .skip_character = true };
            },

            '"' => {
                if (arg_state.* == .single_quoted) {
                    return .{ .skip_character = false };
                }

                if (arg_state.* != .double_quoted) {
                    arg_state.* = .double_quoted;
                    // bump the char iteration. we dont want to store the "
                    return .{ .skip_character = true };
                }

                arg_state.* = .normal;
                return .{ .skip_character = true };
            },

            '\'' => {
                if (arg_state.* == .double_quoted) {
                    return .{ .skip_character = false };
                }

                if (arg_state.* != .single_quoted) {
                    arg_state.* = .single_quoted;
                    return .{ .skip_character = true };
                }

                arg_state.* = .normal;
                return .{ .skip_character = true };
            },

            ' ', '\n', '\t' => {
                // std.debug.print("got a separator", .{});
                if (arg_state.* == .separator) return .{ .skip_character = true };

                if (arg_state.* == .single_quoted or arg_state.* == .double_quoted) {
                    return .{ .skip_character = false };
                }

                arg_state.* = .separator;
            },

            else => {
                if (arg_state.* != .single_quoted and arg_state.* != .double_quoted) arg_state.* = .normal;
            },
        }
        return .{ .skip_character = false };
    }

    pub fn deinit(self: *Lexer) void {
        for (self.tokens.items) |*token| {
            token.deinit();
        }

        self.tokens.deinit(self.arena.allocator());

        self.arena.deinit();
    }
};
