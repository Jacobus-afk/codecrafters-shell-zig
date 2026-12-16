const std = @import("std");
const Id = std.process.Child.Id;

pub const JobStatus = enum {
    Running,
    Done,

    pub fn name(self: JobStatus) []const u8 {
        return @tagName(self);
    }
};

pub const Job = struct {
    number: u16,
    process_id: Id,
    command: []const u8,
    status: JobStatus,
};

pub const Jobs = struct {
    arena: std.heap.ArenaAllocator,
    list: std.ArrayList(Job),
    job_number: u16,

    pub fn init(allocator: std.mem.Allocator) Jobs {
        const arena = std.heap.ArenaAllocator.init(allocator);

        return .{
            .arena = arena,
            .list = .empty,
            .job_number = 0,
        };
    }

    pub fn deinit(self: *Jobs) void {
        self.arena.deinit();
    }

    pub fn add(self: *Jobs, pid: Id, cmd: []const []const u8) !u16 {
        const arena_allocator = self.arena.allocator();
        self.job_number += 1;

        const cmd_string = try std.mem.join(arena_allocator, " ", cmd);
        defer arena_allocator.free(cmd_string);

        const cmd_amp = try arena_allocator.print("{s} &", .{cmd_string});

        try self.list.append(arena_allocator, .{
            .number = self.job_number,
            .process_id = pid,
            .command = cmd_amp,
            .status = .Running,
        });

        return self.job_number;
    }

    pub fn printStatus(self: *Jobs, stdout: *std.Io.Writer) !void {
        const len = self.list.items.len;
        if (len == 0) return;

        for (self.list.items, 0..) |job, idx| {
            if (len == idx + 2) {
                try stdout.print("[{d}]-  {s: <24}{s}\n", .{ job.number, job.status.name(), job.command });
            } else if (len == idx + 1) {
                try stdout.print("[{d}]+  {s: <24}{s}\n", .{ job.number, job.status.name(), job.command });
            } else {
                try stdout.print("[{d}]   {s: <24}{s}\n", .{ job.number, job.status.name(), job.command });
            }
        }

        //     var idx: usize = 0;
        //
        //     var job = self.list.items[idx];
        //     try stdout.print("[{d}]+ {s: <24}{s}\n", .{ job.number, job.status.name(), job.command });
        //
        //     if (self.list.items.len == 1) return;
        //
        //     idx += 1;
        //     var job = self.list.items[idx];
        //     try stdout.print("[{d}]+ {s: <24}{s}\n", .{ job.number, job.status.name(), job.command });
        //
        //     while (idx > 0) : (idx -= 1) {
        //         job = self.list.items[idx];
        //         try stdout.print("[{d}]+ {s: <24}{s}\n", .{ job.number, job.status.name(), job.command });
        //     }
    }
};
