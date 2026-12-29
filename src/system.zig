const std = @import("std");

const LoopControls = enum { exit, handled, notfound, unknown };

pub const BuiltinKind = enum {
    exit,
    echo,
    type,
    pwd,
    cd,
    complete,
    jobs,
    history,
    unknown,

    pub fn name(self: BuiltinKind) [:0]const u8 {
        return @tagName(self);
    }
};

pub const TokenKind = enum {
    command,
    argument,
    redirection,
    background,
    pipe,
};

// TODO: do i need notfound, empty and unknown?
pub const CommandKind = enum { builtin, executable, notfound, empty, unknown };

pub const Loop = struct {
    control: LoopControls,
};

pub const System = struct {
    stdout: *std.Io.Writer,
    stderr: *std.Io.Writer,
    stdin: *std.Io.Reader,
    allocator: std.mem.Allocator,
    io: std.Io,
    env_map: *std.process.Environ.Map,
};
