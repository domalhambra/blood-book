// Sends a quote to the Inspiration database in Notion, and nothing else; runs only when asked.
// Leaves quote extraction to highlights.m and all offline storage to Blood.
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import "events.h"
#import "internal.h"
#import "notion.h"

static const NSTimeInterval NBNotionTimeoutSeconds = 20.0;
static const NSUInteger NBNotionChunkLimit = 1900; // Notion caps each rich_text block at 2,000 characters.

// Self-tests talk to a stand-in server on this Mac with a made-up key, never to Notion.
static NSString *notion_base_url(void) {
    return nb_is_testing() ? nb_env(NBEnvNotionURL) : @"https://api.notion.com";
}

static NSString *notion_token(void) {
    if (nb_is_testing()) return @"test";
    NSDictionary *query = @{
        (id)kSecClass: (id)kSecClassGenericPassword,
        (id)kSecAttrService: NBNotionKeychainService,
        (id)kSecReturnData: @YES,
    };
    CFTypeRef data = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)query, &data)) return nil;
    return [[NSString alloc] initWithData:CFBridgingRelease(data) encoding:NSUTF8StringEncoding];
}

// Synchronous HTTP request; must be called off the main thread.
static NSDictionary *notion_request(NSString *method, NSString *path, NSDictionary *body, NSString *token, NSString **wrong) {
    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[notion_base_url() stringByAppendingString:path]]];
    req.HTTPMethod = method;
    req.timeoutInterval = NBNotionTimeoutSeconds;
    [req setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    [req setValue:@"2026-12-01" forHTTPHeaderField:@"Notion-Version"];
    [req setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
    if (body) req.HTTPBody = [NSJSONSerialization dataWithJSONObject:body options:0 error:nil];
    __block NSDictionary *out = nil;
    __block NSString *bad = nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *res, NSError *e) {
        NSInteger code = [(NSHTTPURLResponse *)res statusCode];
        id json = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
        if (e) bad = @"Notion could not be reached. The quote is still in your note.";
        else if (code == 401) bad = @"Notion did not accept the key. Save a new one in the Keychain.";
        else if (code == 404) bad = @"Notion can't see Inspiration. Add it to the connection's content access.";
        else if (code / 100 != 2) bad = [NSString stringWithFormat:@"Notion said no: %@", [json isKindOfClass:NSDictionary.class] ? json[@"message"] ?: @(code) : @(code)];
        else out = [json isKindOfClass:NSDictionary.class] ? json : @{};
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    if (bad) *wrong = bad;
    return bad ? nil : out;
}

static void append_rich_text(NSMutableArray *rich, NSString *s, bool bold) {
    while (s.length) {
        NSUInteger n = MIN(s.length, NBNotionChunkLimit);
        if (n < s.length) n = [s rangeOfComposedCharacterSequenceAtIndex:n].location;
        [rich addObject:@{ @"type": @"text", @"text": @{ @"content": [s substringToIndex:n] }, @"annotations": @{ @"bold": @(bold) } }];
        s = [s substringFromIndex:n];
    }
}

static NSDictionary *text_block(NSString *type, NSString *s) {
    NSMutableArray *rich = [NSMutableArray new];
    append_rich_text(rich, s, false);
    return @{ @"object": @"block", @"type": type, type: @{ @"rich_text": rich } };
}

static NSString *plain_rich_text(NSArray *rich) {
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
        if (rich.count) append_rich_text(rich, @"\n\n", false);
        if (names.count > 1 && [p[0] length] && ![p[0] isEqual:last]) append_rich_text(rich, [p[0] stringByAppendingString:@": "], true);
        append_rich_text(rich, p[2], false);
        last = p[0];
    }
    NSString *who = names.count == 1 ? [names[0] stringByAppendingString:@", "] : @"";
    NSString *when = [parts[0][1] length] ? [parts[0][1] stringByAppendingString:@" in "] : @"from ";
    NSString *caption = [NSString stringWithFormat:@"%@%@my recording “%@”. Automatic transcript, not checked against the audio.", who, when, note];
    return @[ @{ @"object": @"block", @"type": @"quote", @"quote": @{ @"rich_text": rich } }, text_block(@"paragraph", caption) ];
}

static NSString *create_source_page(NSString *db, NSString *title, NSArray *parts, NSArray *quote, NSString *token, NSString **wrong) {
    NSMutableArray *who = [NSMutableArray new];
    NSMutableSet *seen = [NSMutableSet new];
    for (NSArray *p in parts) {
        NSString *name = [p[0] stringByReplacingOccurrencesOfString:@"," withString:@""];
        if (!name.length || [name isEqual:@"Me"] || [name hasPrefix:@"Speaker "] || [seen containsObject:name]) continue;
        [seen addObject:name];
        [who addObject:@{ @"name": name }];
    }
    NSMutableDictionary *props = [@{
        @"Title": @{ @"title": @[ @{ @"text": @{ @"content": title } } ] },
        @"Status": @{ @"status": @{ @"name": @"New" } },
    } mutableCopy];
    if (who.count) props[@"Who"] = @{ @"multi_select": who };
    NSArray *page = [[@[ text_block(@"heading_2", @"Highlights") ] arrayByAddingObjectsFromArray:quote]
                     arrayByAddingObjectsFromArray:@[ text_block(@"heading_2", @"My notes"), text_block(@"paragraph", @""), text_block(@"heading_2", @"Full text") ]];
    NSDictionary *payload = @{ @"parent": @{ @"type": @"data_source_id", @"data_source_id": db }, @"properties": props, @"children": page };
    if (!notion_request(@"POST", @"/v1/pages", payload, token, wrong)) return nil;
    return [NSString stringWithFormat:@"Started “%@” in Inspiration with this quote", title];
}

static NSString *append_to_source_page(NSDictionary *row, NSString *rowName, NSArray *quote, NSString *token, NSString **wrong) {
    NSString *pageId = row[@"id"], *afterId = nil, *cursor = nil;
    bool inHighlights = false, passedHighlights = false;
    do {
        NSString *query = cursor ? [@"&start_cursor=" stringByAppendingString:cursor] : @"";
        NSDictionary *kids = notion_request(@"GET", [NSString stringWithFormat:@"/v1/blocks/%@/children?page_size=100%@", pageId, query], nil, token, wrong);
        if (!kids) return nil;
        for (NSDictionary *k in kids[@"results"]) {
            NSString *type = k[@"type"];
            bool isHeading = [type isEqual:@"heading_1"] || [type isEqual:@"heading_2"];
            if (inHighlights && isHeading) { passedHighlights = true; break; }
            if (isHeading && [[plain_rich_text(k[type][@"rich_text"]) lowercaseString] isEqual:@"highlights"]) inHighlights = true;
            if (inHighlights) afterId = k[@"id"];
        }
        cursor = [kids[@"has_more"] boolValue] ? kids[@"next_cursor"] : nil;
    } while (cursor && !passedHighlights);
    NSDictionary *body = afterId ? @{ @"children": quote, @"position": @{ @"type": @"after_block", @"after_block": @{ @"id": afterId } } } : @{ @"children": quote };
    if (!notion_request(@"PATCH", [NSString stringWithFormat:@"/v1/blocks/%@/children", pageId], body, token, wrong)) return nil;
    return [NSString stringWithFormat:@"Added to “%@” in Inspiration", rowName];
}

static NSString *send_quote(NSArray *parts, NSString *title, NSString *note, NSString **wrong) {
    NSString *db = nb_is_testing() ? @"test-source" : [NSUserDefaults.standardUserDefaults stringForKey:NBPrefInspiration];
    NSString *token = notion_token();
    if (!token.length || !db.length) {
        *wrong = @"Sending needs a Notion key first. The quote is still in your note.";
        return nil;
    }
    NSDictionary *filter = @{ @"filter": @{ @"property": @"Title", @"title": @{ @"contains": title } }, @"page_size": @20 };
    NSDictionary *found = notion_request(@"POST", [NSString stringWithFormat:@"/v1/data_sources/%@/query", db], filter, token, wrong);
    if (!found) return nil;
    NSDictionary *row = nil;
    NSArray *rows = found[@"results"];
    NSString *(^rowTitle)(NSDictionary *) = ^(NSDictionary *r) { return plain_rich_text(r[@"properties"][@"Title"][@"title"]); };
    for (NSDictionary *r in rows) if ([rowTitle(r) caseInsensitiveCompare:title] == NSOrderedSame) row = r;
    if (!row && rows.count == 1) row = rows[0];
    if (!row && rows.count > 1) {
        *wrong = [NSString stringWithFormat:@"%lu sources match “%@”. Send again with more of the title.", (unsigned long)rows.count, title];
        return nil;
    }
    NSArray *quote = quote_blocks(parts, note);
    if (!row) return create_source_page(db, title, parts, quote, token, wrong);
    return append_to_source_page(row, rowTitle(row), quote, token, wrong);
}

int32_t nb_send(const uint8_t *raw, size_t n, const uint8_t *title, size_t m, const uint8_t *note, size_t k) {
    NSMutableArray *parts = [NSMutableArray new];
    for (NSString *p in [nb_str(raw, n) componentsSeparatedByString:@"\x1e"]) {
        NSArray *fields = [p componentsSeparatedByString:@"\x1f"];
        if (fields.count == 3) [parts addObject:fields];
    }
    NSString *to = [nb_str(title, m) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    NSString *from = nb_str(note, k);
    if (!parts.count || !to.length) return -1;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *wrong = nil;
        NSString *ok = send_quote(parts, to, from, &wrong);
        nb_post_async(ok ? [@"sent " stringByAppendingString:ok] : [@"E " stringByAppendingString:wrong ?: @"The quote was not sent."]);
    });
    return 0;
}
