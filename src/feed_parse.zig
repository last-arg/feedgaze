const std = @import("std");
const mem = std.mem;
const Allocator = mem.Allocator;
const print = std.debug.print;
const assert = std.debug.assert;
const Uri = std.Uri;
const sql = @import("sqlite");

const dt = @import("zdt");
const super = @import("superhtml");
const html = @import("html");

const config = @import("./app_config.zig");
const feed_types = @import("./feed_types.zig");
const RssDateTime = feed_types.RssDateTime;
const AtomDateTime = feed_types.AtomDateTime;
const Feed = feed_types.Feed;
const FeedItem = feed_types.FeedItem;
pub const ContentType = feed_types.ContentType;
const util = @import("util.zig");
const is_url = util.is_url;

pub const std_options: std.Options = .{
    // This sets log level based on scope.
    // This overrides global log_level
    // .log_scope_levels = &.{ 
    //     .{.level = .info, .scope = .@"html/tokenizer"},
    //     .{.level = .info, .scope = .@"html/ast"} 
    // },
    // This set global log level
    .log_level = .info,
};

var buffer: [config.max_items]FeedItem.Parsed = undefined;
const ParsedItems = std.ArrayListUnmanaged(FeedItem.Parsed);
items: ParsedItems = .initBuffer(&buffer),
content: []const u8,
io: std.Io,

pub fn init(io: std.Io, content: []const u8) @This() {
    return .{
        .io = io,
        .content = content,
    };
}

pub const ParsedFeed = struct {
    feed: Feed.Parsed,
    items: []FeedItem.Parsed,
};

pub const ValidFeed = struct {
    feed: Feed,
    items: []FeedItem = &.{},
    html_opts: ?HtmlOptions = null,
    item_interval: i64 = feed_types.seconds_in_10_days,
};

test parse_atom {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const content = @embedFile("atom.atom");
    var p: @This() = .init(std.testing.io, content);
    const f_uri = try std.Uri.parse("http://example.org/feed/");
    const p_uri = try std.Uri.parse("http://example.org/");
    const result = try p.parse(arena.allocator(), null, .{
        .feed_url = f_uri,
    });
    const expect_feed = Feed{
        .title = "Example Feed",
        .feed_url = f_uri,
        .page_url = p_uri,
        .updated_timestamp = try AtomDateTime.parse("2012-12-13T18:30:02Z"),
    };
    try std.testing.expectEqualDeep(expect_feed, result.feed);
    const expect_items = [_]FeedItem{ .{
        .title = "Atom-Powered Robots Run Amok Next line",
        .link = try std.Uri.parse("http://example.org/2003/12/13/atom03"),
        .id = "urn:uuid:1225c695-cfb8-4ebb-aaaa-80da344efa6a",
        .updated_timestamp = try AtomDateTime.parse("2008-11-13T18:30:02Z"),
    }, .{
        .title = "Entry one's 1",
        .link = try std.Uri.parse("http://example.org/2008/12/13/entry-1"),
        .id = "urn:uuid:2225c695-dfb8-5ebb-baaa-90da344efa6a",
        .updated_timestamp = try AtomDateTime.parse("2005-12-13T18:30:02Z"),
    } };
    try std.testing.expectEqualDeep(expect_items[0..], result.items);
}

const RssParseState = enum {
    channel,
    item,

    const Self = @This();

    pub fn fromString(str: []const u8) ?Self {
        return std.meta.stringToEnum(Self, str);
    }
};

const RssParseTag = enum {
    title,
    description,
    link,
    pubDate,
    @"dc:date",
    guid,

    const Self = @This();

    pub fn fromString(str: []const u8) ?Self {
        return std.meta.stringToEnum(Self, str);
    }
};

// Sorting item.updated_timestamp
// 1) if all values are null, no sorting
// 2) if mix of nulls and values push nulls to the bottom

fn sortItems(items: []FeedItem.Parsed) void {
    var has_date = false;

    for (items) |item| {
        if (item.updated_timestamp != null) {
            has_date = true;
            break;
        }
    }

    if (has_date) {
        const S = struct {
            pub fn less_than(_: void, lhs: FeedItem.Parsed, rhs: FeedItem.Parsed) bool {
                const lhs_ts = lhs.updated_timestamp orelse return false;
                const rhs_ts = rhs.updated_timestamp orelse return true;
                return lhs_ts > rhs_ts;
            }
        };

        mem.sort(FeedItem.Parsed, items, {}, S.less_than);
    }
}

test "parseRss" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();

    const content = @embedFile("rss2.xml");

    var p: @This() = .init(std.testing.io, content);
    const f_uri = try std.Uri.parse("http://liftoff.msfc.nasa.gov/");
    const result = try p.parse(arena.allocator(), null, .{
        .feed_url = f_uri,
    });

    const expect_feed = Feed{
        .title = "Liftoff News",
        .feed_url = f_uri,
        .page_url = f_uri,
        .updated_timestamp = try RssDateTime.parse("Tue, 10 Jun 2003 04:00:00 +0100"),
    };

    try std.testing.expectEqualDeep(expect_feed, result.feed);
    const expect_items = [_]FeedItem{ .{
        .title = "Star City's Test",
        .link = try std.Uri.parse("http://liftoff.msfc.nasa.gov/news/2003/news-starcity.asp"),
        .updated_timestamp = try RssDateTime.parse("Tue, 03 Jun 2003 09:39:21 GMT"),
        .id = "http://liftoff.msfc.nasa.gov/2003/06/03.html#item573",
    }, .{
        .title = "Sky watchers in Europe, Asia, and parts of Alaska and Canada will experience a &lt;a href=\"http://science.nasa.gov/headlines/y2003/30may_solareclipse.htm\"&gt;partial eclipse of the Sun&lt;/a&gt; on Saturday, May 31st.",
    }, .{
        .title = "Third title",
        .id = "third_id",
    } };
    _ = expect_items; // autofix
    // 'start' is a runtime value. Need value to be runtime to coerce array
    // into a slice.
    var start: usize = 0;
    start = 0;
    // try std.testing.expectEqualDeep(expect_items[start..expect_items.len], result.items);
}

pub const HtmlOptions = struct {
    selector_container: []const u8,
    selector_link: ?[]const u8 = null,
    selector_heading: ?[]const u8 = null,
    selector_date: ?[]const u8 = null,
    date_format: ?[]const u8 = null,

    pub const Raw = struct {
        selector_container: sql.Text,
        selector_link: ?sql.Text = null,
        selector_heading: ?sql.Text = null,
        selector_date: ?sql.Text = null,
        date_format: ?sql.Text = null,

        pub fn strings_len(self: Raw) u64 {
            const link_len = if (self.selector_link) |v| v.data.len else 0;
            const heading_len = if (self.selector_heading) |v| v.data.len else 0;
            const date_len = if (self.selector_date) |v| v.data.len else 0;
            const date_fmt_len = if (self.date_format) |v| v.data.len else 0;
            return self.selector_container.data.len + link_len + heading_len + date_len + date_fmt_len;
        }
    };

    pub fn from_raw(buf: []u8, raw: Raw) !HtmlOptions {
        var result: HtmlOptions = .{
            .selector_container = undefined,
        };

        var w: std.Io.Writer = .fixed(buf);

        w.writeAll(raw.selector_container.data) catch unreachable;
        result.selector_container = w.buffered();

        if (raw.selector_link) |val| {
            const start = w.buffered().len;
            w.writeAll(val.data) catch unreachable;
            result.selector_link = w.buffered()[start..];
        }

        if (raw.selector_heading) |val| {
            const start = w.buffered().len;
            w.writeAll(val.data) catch unreachable;
            result.selector_heading = w.buffered()[start..];
        }

        if (raw.selector_date) |val| {
            const start = w.buffered().len;
            w.writeAll(val.data) catch unreachable;
            result.selector_date = w.buffered()[start..];
        }

        if (raw.date_format) |val| {
            const start = w.buffered().len;
            w.writeAll(val.data) catch unreachable;
            result.date_format = w.buffered()[start..];
        }

        return result;
    }
};

pub fn parse_html(self: *@This(), allocator: Allocator, html_options: HtmlOptions) !ParsedFeed {
    const now_opt: ?dt.Datetime = dt.Datetime.now(self.io, null) catch |err| blk: {
        std.log.warn("Failed to get current datetime. Error: {}", .{err});
        break :blk null;
    };

    const content = self.content;
    var feed: Feed.Parsed = .{};

    const Sel = html.Selector;
    const options = html.ParseOptions{ .non_destructive = true };
    // TODO: should be able to remove @constCast() by making .content type []u8
    var doc = try options.parse(allocator, @constCast(content));
    defer doc.deinit();

    var head_title_iter = doc.query("title");
    if (try head_title_iter.next()) |head_title| blk: {
        const inner_text = head_title.innerTextWithOptions(allocator, .{}) catch |err| {
            std.log.warn("Failed to get <title> text value. Error: {}", .{err});
            break :blk;
        };
        feed.title = inner_text.value;
    }

    var container_sel = try Sel.compileRuntime(allocator, html_options.selector_container);
    defer container_sel.deinit(allocator);

    var iter_items = doc.queryRuntime(container_sel);
    defer iter_items.deinit();

    var heading_sel = if (html_options.selector_heading) |sel| try Sel.compileRuntime(allocator, sel) else null;
    defer if (heading_sel) |*sel| sel.deinit(allocator);
    const headings = &[_]Sel{
        Sel.compile("h1"),
        Sel.compile("h2"),
        Sel.compile("h3"),
        Sel.compile("h4"),
        Sel.compile("h5"),
        Sel.compile("h6"),
    };

    const link_fallback_sel_raw = "a";
    const link_fallback_sel = Sel.compile(link_fallback_sel_raw);
    var link_sel = if (html_options.selector_link) |sel| try Sel.compileRuntime(allocator, sel) else link_fallback_sel;
    defer link_sel.deinit(allocator);

    const time_fallback_sel_raw = "time";
    const time_fallback_sel = Sel.compile(time_fallback_sel_raw);
    var time_sel = if (html_options.selector_date) |sel| try Sel.compileRuntime(allocator, sel) else time_fallback_sel;
    defer time_sel.deinit(allocator);

    while (try iter_items.next()) |node| {
        var title: ?[]const u8 = null;
        var link: ?[]const u8 = null;
        var updated_timestamp: ?i64 = null;

        // Find feed item title
        if (heading_sel) |sel| blk: {
            var heading_iter = node.queryRuntime(sel);
            defer heading_iter.deinit();
            const heading_node = heading_iter.next() catch null orelse break :blk;
            if (heading_node.innerTextWithOptions(allocator, .{})) |inner| {
                title = inner.value;
            } else |err| {
                std.log.warn("Failed to get selector '{s}' feed item title value. Error: {}", .{sel.source, err});
            }
        } else {
            for (headings) |sel| {
                var heading_iter = node.queryRuntime(sel);
                defer heading_iter.deinit();
                const heading_node = heading_iter.next() catch null orelse continue;

                if (heading_node.innerTextWithOptions(allocator, .{})) |inner| {
                    title = inner.value;
                    break;
                } else |err| {
                    std.log.warn("Failed to get fallback feed item title from selector '{s}'. Error: {}", .{sel.source, err});
                }
            }
        }

        // Find feed item link
        blk: {
            var link_iter = node.queryRuntime(link_sel);
            defer link_iter.deinit();
            const link_node_opt = link_iter.next() catch null orelse node: {
                std.log.warn("Could not find link selector '{s}'", .{link_sel.source});

                const do_selectors_match = mem.eql(u8, link_sel.source, link_fallback_sel.source);
                if (do_selectors_match == false) {
                    std.log.warn("Trying default/fallback link selector '{s}'", .{link_fallback_sel_raw});
                    var fallback_iter = node.queryRuntime(link_fallback_sel);
                    defer fallback_iter.deinit();
                    const fallback_node = fallback_iter.next() catch null orelse {
                        std.log.warn("Didn't find fallback link selector '{s}'", .{link_fallback_sel_raw});
                        break :blk;
                    };
                    break :node fallback_node;
                }

                break :node null;
            };

            if (link_node_opt) |link_node| {
                link = link_node.getAttributeValueRaw("href") orelse null;
            }
        }

        // If haven't found feed item title till now
        if (title == null) {
            if (node.innerTextWithOptions(allocator, .{})) |inner| {
                title = inner.value;
            } else |err| {
                std.log.warn("Failed to get fallback text value. Error: {}", .{err});
            }
        }

        {
            var time_iter = node.queryRuntime(time_sel);
            defer time_iter.deinit();
            const time_node_opt = time_iter.next() catch null orelse node: {
                const do_selector_match = mem.eql(u8, time_sel.source, time_fallback_sel.source);
                if (do_selector_match == false) {
                    std.log.warn("Trying default/fallback selector '{s}'", .{time_fallback_sel_raw});
                    var fallback_iter = node.queryRuntime(time_fallback_sel);
                    defer fallback_iter.deinit();
                    const fallback_node = fallback_iter.next() catch null orelse {
                        std.log.warn("Didn't find fallback selector '{s}'", .{time_fallback_sel_raw});
                        break :node null;
                    };
                    break :node fallback_node;

                }
                break :node null;
            };

            if (time_node_opt) |time_node| {
                var time_raw: ?[]const u8 = null;
                if (time_node.getAttributeValueRaw("datetime")) |time_val| {
                    time_raw = time_val;
                } else {
                    if (time_node.innerTextWithOptions(allocator, .{})) |inner| {
                        time_raw = inner.value;
                        break;
                    } else |err| {
                        std.log.warn("Failed to get feed item time value. Error: {}", .{err});
                    }
                }

                if (time_raw) |val| {
                    if (html_options.date_format) |date_fmt| {
                        updated_timestamp = seconds_from_date_format(val, date_fmt, now_opt);
                    } else {
                        updated_timestamp = seconds_from_datetime(val, now_opt);
                    }
                }

            }
        }

        self.items.appendAssumeCapacity(.{
            .title = title,
            .link = link,
            .updated_timestamp = updated_timestamp,
        });

        if (self.items.items.len == self.items.capacity) {
            break;
        }
    }

    return .{
        .feed = feed,
        .items = self.items.items,
    };
}

// ddd MMMM DD YYYY HH:mm:ss GMT+0000 <some long string>
// Example: Sun Feb 19 2023 00:00:00 GMT+0000 (Coordinated Universal Time)
// Used in https://aralroca.com/ feed
pub fn parse_wrong_rss_date(raw: []const u8) ?i64 {
    const len = if (std.mem.indexOfScalar(u8, raw, '(')) |val| val - 1 else raw.len;
    const date_raw = raw[4..len];
    const date = dt.Datetime.fromString(date_raw, "%:b %d %Y %H:%M:%S GMT%z") catch return null;
    return @intCast(date.toUnix(.second));
}

const DateValue = struct {
    str: []const u8,
    index: usize,
};

pub fn seconds_from_date_format(raw: []const u8, date_format: []const u8, now_opt: ?dt.Datetime) ?i64 {
    assert(raw.len > 0);
    assert(date_format.len > 0);
    assert(raw[0] != ' ' and raw[raw.len - 1] != ' ');

    var buf: [7]DateValue = undefined;
    var date_fmts = std.ArrayListUnmanaged(DateValue).initBuffer(&buf);
    var has_year_fmt = false;
    var has_month_fmt = false;
    var has_day_fmt = false;

    if (mem.indexOf(u8, date_format, "YYYY")) |index| {
        has_year_fmt = true;
        date_fmts.appendAssumeCapacity(.{
            .str = "YYYY",
            .index = index,
        });
    } else if (mem.indexOf(u8, date_format, "YY")) |index| {
        has_year_fmt = true;
        date_fmts.appendAssumeCapacity(.{
            .str = "YY",
            .index = index,
        });
    }

    if (mem.indexOf(u8, date_format, "MMM")) |index| {
        has_month_fmt = true;
        date_fmts.appendAssumeCapacity(.{
            .str = "MMM",
            .index = index,
        });
    } else if (mem.indexOf(u8, date_format, "MM")) |index| {
        has_month_fmt = true;
        date_fmts.appendAssumeCapacity(.{
            .str = "MM",
            .index = index,
        });
    }

    if (mem.indexOf(u8, date_format, "DD")) |index| {
        has_day_fmt = true;
        date_fmts.appendAssumeCapacity(.{
            .str = "DD",
            .index = index,
        });
    }

    if (mem.indexOf(u8, date_format, "HH")) |index| {
        date_fmts.appendAssumeCapacity(.{
            .str = "HH",
            .index = index,
        });
    }

    if (mem.indexOf(u8, date_format, "mm")) |index| {
        date_fmts.appendAssumeCapacity(.{
            .str = "mm",
            .index = index,
        });
    }

    if (mem.indexOf(u8, date_format, "ss")) |index| {
        date_fmts.appendAssumeCapacity(.{
            .str = "ss",
            .index = index,
        });
    }

    if (mem.indexOf(u8, date_format, "Z")) |index| {
        date_fmts.appendAssumeCapacity(.{ .str = "Z",
            .index = index,
        });
    }

    std.mem.sort(DateValue, date_fmts.items, {}, struct{
        fn less_than(_: void, lhs: DateValue, rhs: DateValue) bool {
            return lhs.index < rhs.index;
        }
    }.less_than);

    var datetime_fields: dt.Datetime.Fields = .{};

    // TODO: convert html date format to zdt date format
    for (date_fmts.items, 0..) |date_fmt, date_i| {
        const fmt_len = date_fmt.str.len;
        const end = blk: {
            if (mem.eql(u8, date_format, "Z")) {
                const next_i = date_i + 1;
                if (next_i < raw.len) {
                    // TODO: might need to trim raw value end
                    break :blk date_fmts.items[next_i].index;
                }
                break :blk raw.len;
            }

            break :blk @min(date_fmt.index + fmt_len, raw.len);
        };
        const raw_value = raw[date_fmt.index..end];

        const first = raw_value[0];
        if (first >= '0' and first <= '9' and !mem.eql(u8, "Z", date_format)) {
            var end_number = raw_value.len;
            for (raw_value, 0..) |char, i| {
                if (char < '0' or char > '9') {
                    end_number = i;
                    break;
                }
            }
            if (end_number == 0) {
                std.log.warn("Date value '{s}' does not start with a number", .{raw_value});
                continue;
            } else if (end_number < fmt_len) {
                const diff = fmt_len - end_number;
                for (date_fmts.items[date_i + 1..]) |*date_rest| {
                    date_rest.index -= diff;
                }
            }
            
            const raw_number = raw_value[0..end_number];
            if (std.fmt.parseUnsigned(i16, raw_number, 10)) |value| {
                if (std.mem.eql(u8, "YY", date_fmt.str)) {
                    datetime_fields.year = 2000 + value;
                } else if (std.mem.eql(u8, "YYYY", date_fmt.str)) {
                    datetime_fields.year = @intCast(value);
                } else if (std.mem.eql(u8, "MM", date_fmt.str)) {
                    datetime_fields.month = @intCast(value);
                } else if (std.mem.eql(u8, "DD", date_fmt.str)) {
                    datetime_fields.day = @intCast(value);
                } else if (std.mem.eql(u8, "HH", date_fmt.str)) {
                    datetime_fields.hour = @intCast(value);
                } else if (std.mem.eql(u8, "mm", date_fmt.str)) {
                    datetime_fields.minute = @intCast(value);
                } else if (std.mem.eql(u8, "ss", date_fmt.str)) {
                    datetime_fields.second = @intCast(value);
                }
            } else |_| {
                // NOTE: This should not happen.
                std.log.warn("Failed to parse date value '{s}' to number", .{raw_number});
            }
        } else if (std.mem.eql(u8, "MMM", date_fmt.str)) {
            if (dt.Datetime.fromString(raw_value, "%:b")) |val| {
                datetime_fields.month = val.month;
            } else |err| {
                std.log.warn("Failed to parse months abbreviated value from '{s}'. Error: {}", .{raw_value, err});
            }
        } else if (std.mem.eql(u8, "Z", date_fmt.str)) {
            const index = date_fmt.index;
            const tz_raw = raw[index..];
            if (dt.Datetime.fromString("%z", tz_raw)) |val| {
                if (val.tz) |tz| {
                    datetime_fields.tz_options = .{ .tz = tz };
                } else if (val.utc_offset) |utc_offset| {
                    datetime_fields.tz_options = .{ .utc_offset = utc_offset };
                }
            } else |err| {
                std.log.warn("Failed to parse time zone value '{s}'. Error: {}", .{tz_raw, err});
            }
        } else {
            std.log.warn("Failed to find valid date value for '{s}' from '{s}'", .{date_fmt.str, raw_value});
        }
    }

    if (!has_year_fmt or !has_month_fmt or !has_day_fmt) {
        if (now_opt) |now| {
            if (!has_year_fmt) {
                datetime_fields.year = now.year;
            }
            if (!has_month_fmt) {
                datetime_fields.month = now.month;
            }
            if (!has_day_fmt) {
                datetime_fields.day = now.day;
            }
        }
    }

    const r = dt.Datetime.fromFields(datetime_fields) catch return null;

    return @intCast(r.toUnix(.second));
}

// NOTE: <time> valid set of date formats 
// https://developer.mozilla.org/en-US/docs/Web/HTML/Element/time
pub fn seconds_from_datetime(raw: []const u8, now_opt: ?dt.Datetime) ?i64 {
    if (raw.len == 4) {
        // - YYYY
        const year = std.fmt.parseUnsigned(i16, raw, 10) catch {
            std.log.warn("Failed to parse 4 character length value '{s}' to year.", .{raw});
            return null;
        };
        const date: dt.Datetime = .{.year = year };
        return @intCast(date.toUnix(.second));
    }

    const dash_count = mem.count(u8, raw, "-");
    const iso_len = 10;
    const _date = blk: {
        if (dash_count > 0) {
            if (dash_count == 2 and raw.len >= iso_len) {
                break :blk dt.Datetime.fromString(raw[0..iso_len], "%Y-%m-%d") catch {
                    std.log.warn("Failed to parse full date from date format 'YYYY-MM-DD'. Failed input '{s}'", .{raw});
                    return null;
                };
            } else if (dash_count == 1) {
                if (raw.len == 5 and raw[2] == '-') {
                    // - MM-DD
                    const _date = dt.Datetime.fromString(raw, "%m-%d") catch {
                        std.log.warn("Failed to parse date format 'MM-DD'. Failed input '{s}'", .{raw});
                        return null;
                    };

                    var date = now_opt orelse return null;
                    date.month = _date.month;
                    date.day = _date.day;
                    break :blk date;
                } else if (raw.len == 7 and raw[4] == '-') {
                    // - YYYY-MM
                    break :blk dt.Datetime.fromString(raw, "%Y-%m") catch {
                        std.log.warn("Failed to parse date format 'YYYY-MM'. Failed input '{s}'", .{raw});
                        return null;
                    };
                } else if (raw.len == 8 and raw[4] == '-' and raw[5] == 'W') {
                    // - YYYY-WWW
                    break :blk dt.Datetime.fromString(raw, "%Y-W%W") catch {
                        std.log.warn("Failed to parse date format 'YYYY-MM'. Failed input '{s}'", .{raw});
                        return null;
                    };
                }
            }
        }
        break :blk null;
    };

    var date = _date orelse return null;

    var rest = mem.trimStart(u8, raw[iso_len..], " T");
    const time_end = mem.indexOfAny(u8, rest, ".+-Z") orelse rest.len;
    const time_raw = rest[0..time_end];

    if (time_raw.len > 0) {
        var has_time = false;
        if (dt.Datetime.fromString(time_raw, "%H:%M:%S") catch
            dt.Datetime.fromString(time_raw, "%H:%M") catch
            dt.Datetime.fromString(time_raw, "%H")) |val| {

            date.hour = val.hour;
            date.minute = val.minute;
            date.second = val.second;

            has_time = true;
        } else |err| {
            std.log.warn("Failed to parse time (hour, minute, second) value values from '{s}'. Error: {}", .{time_raw, err});
        }

        rest = rest[time_end..];
    
        if (has_time) if (mem.indexOfAny(u8, rest, "-+")) |index| {
            const tz_raw = rest[index..];
            if (dt.Datetime.fromString("%z", tz_raw)) |val| {
                date.tz = val.tz;
                date.utc_offset = val.utc_offset;
            } else |err| {
                std.log.warn("Failed to parse time zone from '{s}'. Error: {}", .{tz_raw, err});
            }
        };
    }

    return @intCast(date.toUnix(.second));
}

pub fn getContentType(content: []const u8) ?ContentType {
    var tokenizer: super.html.Tokenizer = .{
        .language = .xml,
    };

    while (tokenizer.next(content)) |token| {
        switch (token) {
            .tag_name,
            .attr => {},
            .doctype => |in| {
                if (in.name) |name| if (std.ascii.eqlIgnoreCase("html", name.slice(content))) {
                    return .html;
                };
            },
            .tag => |in| {
                const name = in.name.slice(content);
                if (mem.eql(u8, "feed", name)) {
                    return .atom;
                } else if (mem.eql(u8, "rss", name)) {
                    return .rss;
                } else if (std.ascii.eqlIgnoreCase("html", name)) {
                    return .html;
                }
            },
            .text,
            .comment,
            .parse_error => {},
        }
    }

    return null;
}

test "getContentType" {
    const rss =
        \\<!-- Comment -->
        \\<?xml version="1.0"?>
        \\<rss version="2.0">
        \\   <channel>
        \\   </channel>
        \\</rss>
    ;
    const rss_type = getContentType(rss);
    try std.testing.expectEqual(ContentType.rss, rss_type.?);

    const atom =
        \\<!-- Comment -->
        \\<?xml version="1.0" encoding="utf-8"?>
        \\<feed xmlns="http://www.w3.org/2005/Atom">
        \\</feed>
    ;
    const atom_type = getContentType(atom);
    try std.testing.expectEqual(ContentType.atom, atom_type.?);

    const html_raw =
        \\<!-- Comment -->
        \\<!DOCTYPE html>
    ;
    const html_type = getContentType(html_raw);
    try std.testing.expectEqual(ContentType.html, html_type.?);
}

const ParseOptions = struct {
    feed_id: Feed.ID = .unassigned,
    feed_url: std.Uri,
    feed_to_update: ?feed_types.FeedToUpdate = null,
};

pub fn parse(self: *@This(), allocator: Allocator, html_options: ?HtmlOptions, opts: ParseOptions) !ValidFeed {
    // Server might return wrong content/file type for content. Like: 'https://jakearchibald.com/'
    const ct = getContentType(mem.trim(u8, self.content, &std.ascii.whitespace)) orelse return error.UnknownContentType;

    const parsed = switch (ct) {
        .atom => try self.parse_atom(allocator),
        .rss => self.parse_rss(),
        .html => if (html_options) |h_opts| try self.parse_html(allocator, h_opts) else {
            std.log.err("Failed to parse html because there are no html options.", .{});
            return error.NoHtmlOptions;
        },
        .xml => return error.NotAtomOrRss,
    };

    var result: ValidFeed = .{
        .feed = .{ .feed_url = opts.feed_url },
    };

    if (opts.feed_id != .unassigned) {
        result.feed.feed_id = opts.feed_id;
    }

    if (ct == .html) {
        assert(html_options != null);
        result.html_opts = html_options;
        result.feed.page_url = result.feed.feed_url;
    }

    const base = result.feed.feed_url;

    var buf_arr: [2 * 1024]u8 = undefined;

    if (parsed.feed.title) |title| {
        result.feed.title = trim_cdata(title);
    }

    if (parsed.feed.page_url) |value| {
        const page_url = trim_cdata(value) ;
        if (is_relative_path(page_url)) {
            var buf: []u8 = &buf_arr;
            std.mem.copyForwards(u8, buf, page_url);
            result.feed.page_url = try Uri.resolveInPlace(base, page_url.len, &buf);
        } else {
            result.feed.page_url = try Uri.parse(page_url);
        }
    }

    sortItems(parsed.items);

    const now_seconds = std.Io.Clock.real.now(self.io).toSeconds();
    result.feed.updated_timestamp = parsed.feed.updated_timestamp orelse blk: {
        if (result.items.len > 0 and result.items[0].updated_timestamp != null) {
            // make feed date newest item date
            break :blk result.items[0].updated_timestamp;
        }

        break :blk now_seconds;
    };

    if (parsed.items.len > 1) {
        result.item_interval = get_item_interval(parsed.items, now_seconds);
    }

    var feed_items: std.ArrayListUnmanaged(FeedItem) = try .initCapacity(allocator, parsed.items.len);
    errdefer feed_items.deinit(allocator);

    const i64_max = std.math.minInt(i64);
    const timestamp_max = if (opts.feed_to_update) |f| f.latest_updated_timestamp orelse i64_max else i64_max;
    outer: for (parsed.items) |item| {
        if (item.updated_timestamp) |ts| if (ts <= timestamp_max) {
            break :outer;
        };

        var new_item: FeedItem = .{
            .title = "",
            .feed_id = result.feed.feed_id,
            .updated_timestamp = item.updated_timestamp,
        };

        if (item.id) |value| {
            const item_id = trim_cdata(value) ;
            if (opts.feed_to_update) |f| if (mem.eql(u8, item_id, f.latest_item_id orelse "")) {
                break :outer;
            };

            new_item.id = item_id;
        }

        if (item.link) |value| {
            var link = trim_cdata(value) ;
            var link_writer: std.Io.Writer = .fixed(&buf_arr);

            if (is_relative_path(link)) {
                const decoded = std.Uri.percentDecodeBackwards(link_writer.buffer, link);
                try link_writer.writeAll(decoded);
                const link_new = try base.resolveInPlace(decoded.len, &link_writer.buffer);
                link = try std.fmt.allocPrint(allocator, "{f}", .{link_new.fmt(.all)});
            }

            if (opts.feed_to_update) |f| if (mem.eql(u8, link, f.latest_item_link orelse "")) {
                break :outer;
            };

            const link_uri = try std.Uri.parse(link);
            // Don't add feed items with duplicate links
            for (feed_items.items) |feed_item| {
                if (std.meta.eql(feed_item.link.?, link_uri)) {
                    continue :outer;
                }
            }

            new_item.link = link_uri;
        }

        if (item.title) |title| {
            const trimmed = trim_cdata(title);
            if (trimmed.len > config.max_title_len) {
                new_item.title = trimmed[0..config.max_title_len];
                if (mem.findLast(u8, new_item.title, &std.ascii.whitespace)) |index| {
                    new_item.title = new_item.title[0..index];
                }
            } else {
                new_item.title = trimmed;
            }
        }

        feed_items.appendAssumeCapacity(new_item);
    }

    result.items = feed_items.items;
    
    return result;
}

pub fn get_item_interval(items: []FeedItem.Parsed, now_seconds: i64) i64 {
    const ft = feed_types;

    var result: i64 = ft.seconds_in_10_days;
    if (items.len == 0) {
        return result;
    }
    
    var interval = [_]i64{0,0};
    var i: usize = 0;
    for (items[0..]) |item| {
        if (item.updated_timestamp) |ts| {
            interval[i] = ts;
            i += 1;
            if (i >= interval.len) {
                break;
            }
        }
    }

    if (i < interval.len) {
        return result;
    }

    var first, var second = interval;

    if (second == 0) {
        second = first;
        first = now_seconds;
    }

    const diff_min = first - second;

    if (diff_min >= 0) {
        if (diff_min < ft.seconds_in_6_hours) {
            result = ft.seconds_in_3_hours;
        } else if (diff_min < ft.seconds_in_12_hours) {
            result = ft.seconds_in_6_hours;
        } else if (diff_min < ft.seconds_in_1_day) {
            result = ft.seconds_in_12_hours;
        } else if (diff_min < ft.seconds_in_2_days) {
            result = ft.seconds_in_1_day;
        } else if (diff_min < ft.seconds_in_7_days) {
            result = ft.seconds_in_3_days;
        } else if (diff_min < ft.seconds_in_30_days) {
            result = ft.seconds_in_5_days;
        }
    }

    return result;
}

fn is_relative_path(path: []const u8) bool {
    if (path.len == 0 or path[0] == '/' or path[0] == '.') {
        return true;
    }

    return false;
}

fn parse_rss(self: *@This()) ParsedFeed {
    // const content = self.content;

    const feed: Feed.Parsed = .{};
    // var state: RssParseState = .channel;
    // var state_item: ?RssParseTag = null;
    // var current_item: FeedItem.Parsed = .{};

    // var tokenizer: super.html.Tokenizer = .{
    //     .language = .xml,
    // };

    // while (tokenizer.next(content)) |token| {
    //     switch (token) {
    //         .tag_name,
    //         .attr => unreachable,
    //         .doctype => {},
    //         .tag => |tag| {
    //             const tag_str = tag.name.slice(content);
    //             switch (tag.kind) {
    //                 .start => {
    //                     state_item = RssParseTag.fromString(tag_str);
    //                     if (state_item != null) {
    //                         continue;
    //                     }

    //                     if (RssParseState.fromString(tag_str)) |s| {
    //                         state = s;
    //                     }
    //                 },
    //                 .end => {
    //                     if (RssParseState.fromString(tag_str)) |new_state| {
    //                         if (new_state == .item) {
    //                             add_or_replace_item(&self.items, current_item);
    //                             current_item = .{};
    //                         }

    //                         state = .channel;
    //                         state_item = null;
    //                     }
    //                 },
    //                 .start_self,
    //                 .end_self => {},
    //             }
    //         },
    //         .comment => |span| {
    //             const cdata_str = "<![CDATA[";
    //             if (!mem.startsWith(u8, span.slice(content), cdata_str)) {
    //                 continue;
    //             }

    //             const offset = span.start + cdata_str.len;
    //             const loc: feed_types.Location = .{
    //                 .offset = @intCast(offset),
    //                 .len = @intCast(span.end - offset - 3),
    //             };
    //             parse_rss_current_state(&feed, &current_item, state, state_item, loc, content);
    //         },
    //         .text => |span| {
    //             const loc: feed_types.Location = .{.offset = span.start, .len = span.end - span.start };
    //             parse_rss_current_state(&feed, &current_item, state, state_item, loc, content);
    //         },
    //         .parse_error => |err| {
    //             std.log.warn("RSS parsing error: {}\nSource: {s}", .{err.tag, err.span.slice(content)});
    //         },
    //     }

    // }

    return .{ .feed = feed, .items = self.items.items };
}

fn parse_rss_current_state(
    feed: *Feed.Parsed,
    current_item: *FeedItem.Parsed,
    state: RssParseState,
    state_item: ?RssParseTag,
    loc: feed_types.Location,
    content: []const u8,
) void {
    _ = feed; // autofix
    _ = current_item; // autofix
    _ = state; // autofix
    _ = state_item; // autofix
    _ = loc; // autofix
    _ = content; // autofix
    // switch (state) {
    //     .channel => if (state_item) |s| switch (s) {
    //         .title => {
    //             feed.title = loc;
    //         },
    //         .link => {
    //             feed.page_url = loc;
    //         },
    //         .pubDate, .@"dc:date" => {
    //             const date_raw = content[loc.offset..loc.offset + loc.len];
    //             const date_str = mem.trim(u8, date_raw, &std.ascii.whitespace);
    //             feed.updated_timestamp = RssDateTime.parse(date_str) catch 
    //                 AtomDateTime.parse(date_str) catch
    //                 parse_wrong_rss_date(date_str) orelse blk: {
    //                     if (feed.page_url) |page_url_loc| {
    //                         const end = page_url_loc.offset + page_url_loc.len;
    //                         const page_url = content[page_url_loc.offset..end];
    //                         std.log.warn("Failed to parse RSS date '{s}' for '{s}'", .{date_str, page_url});
    //                     } else {
    //                         std.log.warn("Failed to parse RSS date '{s}'", .{date_str});
    //                     }

    //                     break :blk null;
    //                 };
    //         },
    //         .guid, .description => {},

    //     },
    //     .item => if (state_item) |s| switch (s) {
    //         .title => current_item.title = loc,
    //         .description => {
    //             if (current_item.title == null) {
    //                 current_item.title = loc;
    //             }
    //         },
    //         .guid => current_item.id = loc,
    //         .link => current_item.link = loc,
    //         .pubDate, .@"dc:date" => {
    //             const date_raw = content[loc.offset..loc.offset + loc.len];
    //             const date_str = mem.trim(u8, date_raw, &std.ascii.whitespace);
    //             current_item.updated_timestamp = RssDateTime.parse(date_str) catch 
    //                 AtomDateTime.parse(date_str) catch
    //                 parse_wrong_rss_date(date_str) orelse  blk: {
    //                     if (feed.page_url) |page_url_loc| {
    //                         const end = page_url_loc.offset + page_url_loc.len;
    //                         const page_url = content[page_url_loc.offset..end];
    //                         std.log.warn("Failed to parse RSS date '{s}' for '{s}'", .{date_str, page_url});
    //                     } else {
    //                         std.log.warn("Failed to parse RSS date '{s}'", .{date_str});
    //                     }
    //                     break :blk null;
    //                 };
    //         },
    //     },
    // }
}

fn get_item_node_value(allocator: Allocator, root: anytype, comptime tag_name: []const u8, comptime attr_name_opt: ?[]const u8) ![]const u8 {
    var iter = root.query(tag_name);
    const node = (try iter.next()) orelse {
        std.log.warn("Atom parsing: failed to get feed item's <{s}> node", .{tag_name});
        return error.NoTitleTag;
    };

    if (attr_name_opt) |attr_name| {
        if (node.getAttributeValueRaw(attr_name)) |value| {
            return value;
        } else {
            std.log.warn("Atom parsing: Didn't find attribute '{s}' in <{s}>", .{attr_name, tag_name});
            return error.NoAttributeInTag;
        }
    } else {
        if (node.innerTextWithOptions(allocator, .{})) |inner| {
            return inner.value;
        } else |err| {
            std.log.warn("Atom parsing: failed to get <{s}> text value. Error: {}", .{tag_name, err});
            return error.NoTitle;
        }
    }
}

fn trim_cdata(data: []const u8) []const u8 {
    const start_needle = "<![CDATA[";
    const end_needle = "]]>";
    const is_cdata = mem.startsWith(u8, data, start_needle) and mem.endsWith(u8, data, end_needle);
    const start = @intFromBool(is_cdata) * start_needle.len;
    const end = data.len - @intFromBool(is_cdata) * end_needle.len;
    return data[start..end];
}

fn parse_atom(self: *@This(), allocator: Allocator) !ParsedFeed {
    const content: []u8 = @constCast(self.content);

    const options = html.ParseOptions{ .non_destructive = true };
    // TODO: should be able to remove @constCast() by making .content type []u8
    var doc = try options.parse(allocator, content);
    defer doc.deinit();

    var feed: Feed.Parsed = .{};

    if (doc.findFirstTag("title")) |node| {
        if (node.innerTextWithOptions(allocator, .{})) |inner| {
            feed.title = inner.value;
        } else |err| {
            std.log.warn("Failed to get feed's <title> text value. Error: {}", .{err});
        }
    }

    var iter_link = doc.query("feed > link");
    while (try iter_link.next()) |node| {
        const rel = node.getAttributeValueRaw("rel") orelse "alternate";
        if (mem.eql(u8, rel, "alternate")) {
            if (node.getAttributeValueRaw("href") ) |val| {
                feed.page_url = val;
                break;
            }
        }
    }

    if (doc.findFirstTag("updated")) |node| {
        if (node.innerTextWithOptions(allocator, .{})) |inner| {
            if (AtomDateTime.parse(inner.value) catch RssDateTime.parse(inner.value)) |ts| {
                feed.updated_timestamp = ts;
            } else |err| {
                std.log.warn("Atom parsing: Failed to parse feed's date '{s}'. Error: {}", .{inner.value, err});
            }

        } else |err| {
            std.log.warn("Failed to get feed's <updated> text value. Error: {}", .{err});
        }
    }

    var entry_iter = doc.query("entry");
    defer entry_iter.deinit();

    while (try entry_iter.next()) |entry| {
        var item_tmp: FeedItem.Parsed = .{};

        if (get_item_node_value(allocator, entry, "title", null)) |value| {
            item_tmp.title = value;
        } else |_| {
            continue;
        }

        if (get_item_node_value(allocator, entry, "id", null)) |value| {
            item_tmp.id = value;
        } else |_| {
            continue;
        }

        if (get_item_node_value(allocator, entry, "link", "href")) |value| {
            item_tmp.link = value;
        } else |_| {
            continue;
        }

        if (get_item_node_value(allocator, entry, "updated", null)) |value| {
            if (AtomDateTime.parse(value) catch RssDateTime.parse(value)) |ts| {
                item_tmp.updated_timestamp = ts;
            } else |err| {
                std.log.warn("Atom parsing: Failed to parse item's date '{s}'. Error: {}", .{value, err});
            }
        } else |_| {
            continue;
        }

        if (self.items.items.len < self.items.capacity) {
            self.items.appendAssumeCapacity(item_tmp);
        } else if (item_tmp.updated_timestamp) |updated_ts| {
            assert(self.items.items.len > 0);
            assert(self.items.items.len == self.items.capacity);
            var iter = mem.reverseIterator(self.items.items);
            var replace_index: ?usize = null;
            var found_null_timestamp = false;
            var max_updated_ts: i64 = std.math.maxInt(i64);
            while (iter.next()) |item| {
                if (item.updated_timestamp) |ts| {
                    if (ts < max_updated_ts) {
                        max_updated_ts = ts;
                        replace_index = iter.index;
                    }
                } else {
                    found_null_timestamp = true;
                    replace_index = iter.index;
                    break;
                }
            }

            if (updated_ts < max_updated_ts or found_null_timestamp) {
                const index = replace_index orelse unreachable;
                self.items.replaceRangeAssumeCapacity(index, 1, &.{item_tmp});
            }
        }
    }

    return .{ .feed = feed, .items = self.items.items };
}
