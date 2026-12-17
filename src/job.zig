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
        self.job_number = if (self.list.items.len == 0) 0 else blk: {
            var highest: u16 = 0;
            for (self.list.items) |job| {
                if (job.number > highest) highest = job.number;
            }
            break :blk highest;
        };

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

    pub fn updateBackgroundJobs(
        self: *Jobs,
        stdout: *std.Io.Writer,
        filter: ?JobStatus,
    ) !void {
        const len = self.list.items.len;
        if (len == 0) return;

        self.checkBackgroundJobs();

        const arena_allocator = self.arena.allocator();

        var doneJobs = try self.printStatusesFiltered(
            stdout,
            arena_allocator,
            filter,
        ) orelse return;

        defer doneJobs.deinit(arena_allocator);

        self.reapDoneBackgroundJobs(doneJobs);
    }

    fn printStatusesFiltered(
        self: *Jobs,
        stdout: *std.Io.Writer,
        allocator: std.mem.Allocator,
        filter: ?JobStatus,
    ) !?std.ArrayList(usize) {
        const len = self.list.items.len;
        if (len == 0) return null;

        var doneJobs = std.ArrayList(usize).empty;

        for (self.list.items, 0..) |job, idx| {
            if (filter) |flt| {
                if (job.status != flt) continue;
            }

            var command = job.command;
            if (job.status == .Done) {
                try doneJobs.insert(allocator, 0, idx);
                command = std.mem.trimEnd(u8, command, " &");
            }

            if (len == idx + 2) {
                try stdout.print("[{d}]-  {s: <24}{s}\n", .{ job.number, job.status.name(), command });
            } else if (len == idx + 1) {
                try stdout.print("[{d}]+  {s: <24}{s}\n", .{ job.number, job.status.name(), command });
            } else {
                try stdout.print("[{d}]   {s: <24}{s}\n", .{ job.number, job.status.name(), command });
            }
        }

        return doneJobs;
    }

    fn checkBackgroundJobs(self: *Jobs) void {
        for (self.list.items) |*job| {
            if (job.status == .Done) continue;

            // got this from, not sure if there's a better way to query background jobs
            // https://github.com/nathanielketema/shellu/blob/5d8add630939f8a51c94286ccaf90bfca81a228e/src/builtins.zig#L307
            if (std.c.waitpid(job.process_id, null, std.c.W.NOHANG) > 0) job.status = .Done;
        }
    }

    fn reapDoneBackgroundJobs(self: *Jobs, doneJobs: std.ArrayList(usize)) void {
        // doneJobs have to be populated in reverse order for this to work

        for (doneJobs.items) |idx| {
            _ = self.list.orderedRemove(idx);
        }
    }
};
