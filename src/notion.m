// Sends a quote to a Notion database called Inspiration, and nothing else. It runs only when asked.
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#include "bridge.h"

static NSString *text(const uint8_t *s, size_t n) { return [[NSString alloc] initWithBytes:s length:n encoding:NSUTF8StringEncoding] ?: @""; }
static NSString *env(NSString *k) { return NSProcessInfo.processInfo.environment[k]; }
static void say(NSString *s) { dispatch_async(dispatch_get_main_queue(), ^{ nb_post(s); }); }

// Tests talk to a server on this Mac with a made-up key, never to Notion.
static bool testing(void) { return env(@"BLOODBOOK_DIR") != nil; }
static NSString *base(void) { return testing() ? env(@"BLOODBOOK_NOTION_URL") : @"https://api.notion.com"; }

static NSString *key(void) {
    if (testing()) return @"test";
    NSDictionary *q = @{ (id)kSecClass: (id)kSecClassGenericPassword, (id)kSecAttrService: @"notebook-notion-token", (id)kSecReturnData: @YES };
    CFTypeRef d = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)q, &d)) return nil;
    return [[NSString alloc] initWithData:CFBridgingRelease(d) encoding:NSUTF8StringEncoding];
}

// Waits for the answer, so it must not run on the main thread.
static NSDictionary *ask(NSString *method, NSString *path, NSDictionary *body, NSString *token, NSString **wrong) {
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[base() stringByAppendingString:path]]];
    r.HTTPMethod = method;
    r.timeoutInterval = 20;
    [r setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    [r setValue:@"2026-12-01" forHTTPHeaderField:@"Notion-Version"];
    [r setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    if (body) r.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    __block NSDictionary *out = nil;
    __block NSString *bad = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *res, NSError *e) {
        NSInteger code = [(NSHTTPURLResponse *)res statusCode];
        id j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if (e) bad = @"Notion could not be reached. The quote is still in your note.";
        else if (code == 401) bad = @"Notion did not accept the key. Save a new one in the Keychain.";
        else if (code == 404) bad = @"Notion can't see Inspiration. Add it to the connection's content access.";
        else if (code / 100 != 2) bad = [NSString stringWithFormat:@"Notion said no: %@", [j isKindOfClass:NSDictionary.class] ? j[@"message"] ?: @(code) : @(code)];
        else out = [j isKindOfClass:NSDictionary.class] ? j : @{};
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    if (bad) *wrong = bad;
    return bad ? nil : out;
}

// Notion takes at most 2,000 characters in one piece of text.
static void add(NSMutableArray *rich, NSString *s, bool bold) {
    while (s.length) {
        NSUInteger n = MIN(s.length, (NSUInteger)1900);
        if (n < s.length) n = [s rangeOfComposedCharacterSequenceAtIndex:n].location;
        [rich addObject:@{ @"type": @"text", @"text": @{ @"content": [s substringToIndex:n] }, @"annotations": @{ @"bold": @(bold) } }];
        s = [s substringFromIndex:n];
    }
}
static NSDictionary *block(NSString *type, NSString *s) {
    NSMutableArray *rich = [NSMutableArray new];
    add(rich, s, false);
    return @{ @"object": @"block", @"type": type, type: @{ @"rich_text": rich } };
}
static NSString *read_rich(NSArray *rich) {
    NSMutableString *s = [NSMutableString new];
    for (NSDictionary *r in rich) [s appendString:r[@"plain_text"] ?: @""];
    return s;
}

static NSArray *quote_blocks(NSArray<NSArray<NSString *> *> *parts, NSString *note) {
    NSMutableOrderedSet *names = [NSMutableOrderedSet new];
    for (NSArray *p in parts) if ([p[0] length]) [names addObject:p[0]];
    NSMutableArray *rich = [NSMutableArray new];
    NSString *last = @"";
    for (NSArray *p in parts) {
        if (rich.count) add(rich, @"\n\n", false);
        if (names.count > 1 && [p[0] length] && ![p[0] isEqual:last]) add(rich, [p[0] stringByAppendingString:@": "], true);
        add(rich, p[2], false);
        last = p[0];
    }
    NSString *who = names.count == 1 ? [names[0] stringByAppendingString:@", "] : @"";
    NSString *when = [parts[0][1] length] ? [parts[0][1] stringByAppendingString:@" in "] : @"from ";
    NSString *under = [NSString stringWithFormat:@"%@%@my recording “%@”. Automatic transcript, not checked against the audio.", who, when, note];
    return @[ @{ @"object": @"block", @"type": @"quote", @"quote": @{ @"rich_text": rich } }, block(@"paragraph", under) ];
}

static NSString *send(NSArray *parts, NSString *title, NSString *note, NSString **wrong) {
    NSString *db = testing() ? @"test-source" : [NSUserDefaults.standardUserDefaults stringForKey:@"inspiration"];
    NSString *token = key();
    if (!token.length || !db.length) { *wrong = @"Sending needs a Notion key first. The quote is still in your note."; return nil; }
    NSDictionary *found = ask(@"POST", [NSString stringWithFormat:@"/v1/data_sources/%@/query", db], @{ @"filter": @{ @"property": @"Title", @"title": @{ @"contains": title } }, @"page_size": @20 }, token, wrong);
    if (!found) return nil;
    NSDictionary *row = nil;
    NSArray *rows = found[@"results"];
    NSString *(^name)(NSDictionary *) = ^(NSDictionary *r) { return read_rich(r[@"properties"][@"Title"][@"title"]); };
    for (NSDictionary *r in rows) if ([name(r) caseInsensitiveCompare:title] == NSOrderedSame) row = r;
    if (!row && rows.count == 1) row = rows[0];
    if (!row && rows.count > 1) { *wrong = [NSString stringWithFormat:@"%lu sources match “%@”. Send again with more of the title.", (unsigned long)rows.count, title]; return nil; }
    NSArray *quote = quote_blocks(parts, note);
    if (!row) {
        // A new source starts as New, with only what is certain filled in.
        NSMutableArray *who = [NSMutableArray new];
        NSMutableSet *seen = [NSMutableSet new];
        for (NSArray *p in parts) {
            NSString *n = [p[0] stringByReplacingOccurrencesOfString:@"," withString:@""];
            if (!n.length || [n isEqual:@"Me"] || [n hasPrefix:@"Speaker "] || [seen containsObject:n]) continue;
            [seen addObject:n];
            [who addObject:@{ @"name": n }];
        }
        NSMutableDictionary *props = [@{ @"Title": @{ @"title": @[ @{ @"text": @{ @"content": title } } ] }, @"Status": @{ @"status": @{ @"name": @"New" } } } mutableCopy];
        if (who.count) props[@"Who"] = @{ @"multi_select": who };
        NSArray *page = [[@[ block(@"heading_2", @"Highlights") ] arrayByAddingObjectsFromArray:quote] arrayByAddingObjectsFromArray:@[ block(@"heading_2", @"My notes"), block(@"paragraph", @""), block(@"heading_2", @"Full text") ]];
        if (!ask(@"POST", @"/v1/pages", @{ @"parent": @{ @"type": @"data_source_id", @"data_source_id": db }, @"properties": props, @"children": page }, token, wrong)) return nil;
        return [NSString stringWithFormat:@"Started “%@” in Inspiration with this quote", title];
    }
    // Add it at the end of the page's Highlights.
    NSString *page = row[@"id"], *after = nil, *next = nil;
    bool inside = false, over = false;
    do {
        NSDictionary *kids = ask(@"GET", [NSString stringWithFormat:@"/v1/blocks/%@/children?page_size=100%@", page, next ? [@"&start_cursor=" stringByAppendingString:next] : @""], nil, token, wrong);
        if (!kids) return nil;
        for (NSDictionary *k in kids[@"results"]) {
            NSString *type = k[@"type"];
            bool top = [type isEqual:@"heading_1"] || [type isEqual:@"heading_2"];
            if (inside && top) { over = true; break; }
            if (top && [[read_rich(k[type][@"rich_text"]) lowercaseString] isEqual:@"highlights"]) inside = true;
            if (inside) after = k[@"id"];
        }
        next = [kids[@"has_more"] boolValue] ? kids[@"next_cursor"] : nil;
    } while (next && !over);
    NSDictionary *body = after ? @{ @"children": quote, @"position": @{ @"type": @"after_block", @"after_block": @{ @"id": after } } } : @{ @"children": quote };
    if (!ask(@"PATCH", [NSString stringWithFormat:@"/v1/blocks/%@/children", page], body, token, wrong)) return nil;
    return [NSString stringWithFormat:@"Added to “%@” in Inspiration", name(row)];
}

int32_t nb_send(const uint8_t *raw, size_t n, const uint8_t *title, size_t m, const uint8_t *note, size_t k) {
    NSMutableArray *parts = [NSMutableArray new];
    for (NSString *p in [text(raw, n) componentsSeparatedByString:@"\x1e"]) {
        NSArray *f = [p componentsSeparatedByString:@"\x1f"];
        if (f.count == 3) [parts addObject:f];
    }
    NSString *to = [text(title, m) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet], *from = text(note, k);
    if (!parts.count || !to.length) return -1;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *wrong = nil, *ok = send(parts, to, from, &wrong);
        say(ok ? [@"sent " stringByAppendingString:ok] : [@"E " stringByAppendingString:wrong ?: @"The quote was not sent."]);
    });
    return 0;
}
