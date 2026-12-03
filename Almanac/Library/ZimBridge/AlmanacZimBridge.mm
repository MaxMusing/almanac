#import "AlmanacZimBridge.h"

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdocumentation"
#include "zim/archive.h"
#include "zim/entry.h"
#include "zim/item.h"
#include "zim/search.h"
#include "zim/suggestion.h"
#include "zim/error.h"
#pragma clang diagnostic pop

#include <cmath>
#include <mutex>
#include <unordered_map>
#include <string>
#include <vector>

@implementation AlmanacZimHit
@end

@implementation AlmanacZimContent
@end

@interface AlmanacZimArchive () {
    zim::Archive *_archive;
    // Reading an archive is safe from any thread, but libzim throws when one archive's
    // full-text or title index is searched from two threads at once. So an archive's searches
    // take turns; different archives still search in parallel (see LibraryReader).
    std::mutex _searchMutex;
}
@property (nonatomic, copy) NSString *filePath;
@end

@implementation AlmanacZimArchive

- (nullable instancetype)initWithPath:(NSString *)path error:(NSError **)error {
    self = [super init];
    if (!self) return nil;
    try {
        _archive = new zim::Archive(path.fileSystemRepresentation);
        self.filePath = path;
    } catch (const std::exception &ex) {
        if (error) {
            *error = [NSError errorWithDomain:@"AlmanacZim" code:1
                                     userInfo:@{NSLocalizedDescriptionKey: @(ex.what())}];
        }
        return nil;
    }
    return self;
}

- (void)dealloc {
    delete _archive;
    _archive = nullptr;
}

- (zim::Archive *)cxxArchive {
    return _archive;
}

- (NSString *)title {
    try {
        auto meta = _archive->getMetadata("Title");
        if (!meta.empty()) {
            return [NSString stringWithUTF8String:meta.c_str()];
        }
    } catch (...) {}
    return self.filePath.lastPathComponent ?: @"Library";
}

- (NSString *)uuidString {
    try {
        auto uuid = _archive->getUuid();
        NSUUID *ns = [[NSUUID alloc] initWithUUIDBytes:(const unsigned char *)uuid.data];
        return ns.UUIDString.lowercaseString;
    } catch (...) {
        return [[NSUUID UUID] UUIDString].lowercaseString;
    }
}

- (BOOL)hasFullTextIndex {
    try { return _archive->hasFulltextIndex(); } catch (...) { return NO; }
}

// Category, File, Template… pages crowd out articles in Kiwix full-text results.
static BOOL AlmanacIsNonArticle(const std::string &title) {
    static const char *prefixes[] = {"Category:", "File:", "Template:", "Wikipedia:", "Help:", "Portal:",
                                     "Module:", "Draft:", "Special:"};
    for (const char *p : prefixes) {
        if (title.rfind(p, 0) == 0) return YES;
    }
    return NO;
}

// Some archives title a category page without its prefix ("World War II") while its path keeps
// it ("Category:World_War_II"), so the path's last component is checked too.
static BOOL AlmanacIsNonArticleItem(const std::string &title, const std::string &path) {
    if (AlmanacIsNonArticle(title)) return YES;
    size_t slash = path.rfind('/');
    return AlmanacIsNonArticle(slash == std::string::npos ? path : path.substr(slash + 1));
}

- (NSArray<AlmanacZimHit *> *)search:(NSString *)query limit:(NSInteger)limit {
    NSMutableArray<AlmanacZimHit *> *hits = [NSMutableArray array];
    if (query.length == 0 || limit <= 0) return hits;
    std::string q = query.UTF8String ?: "";
    std::lock_guard<std::mutex> turn(_searchMutex);
    try {
        if (_archive->hasFulltextIndex()) {
            std::vector<zim::Archive> archives = {*_archive};
            zim::Searcher searcher(archives);
            auto search = searcher.search(zim::Query(q));
            auto resultSet = search.getResults(0, (int)MIN(3000, limit * 300));
            for (auto it = resultSet.begin(); it != resultSet.end() && hits.count < (NSUInteger)limit; ++it) {
                AlmanacZimHit *hit = [AlmanacZimHit new];
                try {
                    zim::Item item = it->getItem(it->isRedirect());
                    if (AlmanacIsNonArticleItem(item.getTitle(), item.getPath())) continue;
                    hit.path = [NSString stringWithUTF8String:item.getPath().c_str()] ?: @"";
                    hit.title = [NSString stringWithUTF8String:item.getTitle().c_str()] ?: hit.path;
                    hit.score = it.getScore() / 100.f;
                    try {
                        auto snip = it.getSnippet();
                        if (!snip.empty()) {
                            hit.snippet = [NSString stringWithUTF8String:snip.c_str()];
                        }
                    } catch (...) {}
                    [hits addObject:hit];
                } catch (...) {}
            }
        }
        if (hits.count < (NSUInteger)limit) {
            zim::SuggestionSearcher sugg(*_archive);
            auto sres = sugg.suggest(q).getResults(0, (int)MIN(400, limit * 40));
            for (auto it = sres.begin(); it != sres.end() && hits.count < (NSUInteger)limit; ++it) {
                if (AlmanacIsNonArticleItem(it->getTitle(), it->getPath())) continue;
                NSString *path = [NSString stringWithUTF8String:it->getPath().c_str()] ?: @"";
                BOOL dup = NO;
                for (AlmanacZimHit *h in hits) {
                    if ([h.path isEqualToString:path]) { dup = YES; break; }
                }
                if (dup) continue;
                AlmanacZimHit *hit = [AlmanacZimHit new];
                hit.path = path;
                hit.title = [NSString stringWithUTF8String:it->getTitle().c_str()] ?: path;
                hit.score = 0.5f;
                [hits addObject:hit];
            }
        }
    } catch (const std::exception &ex) {
        NSLog(@"Almanac ZIM search error: %s", ex.what());
    }
    return hits;
}

- (nullable AlmanacZimHit *)articleNamed:(NSString *)name {
    if (name.length == 0) return nil;
    std::string path = [name stringByReplacingOccurrencesOfString:@" " withString:@"_"].UTF8String ?: "";
    std::string title = [name stringByReplacingOccurrencesOfString:@"_" withString:@" "].UTF8String ?: "";
    for (int attempt = 0; attempt < 2; attempt++) {
        try {
            zim::Entry entry = attempt == 0 ? _archive->getEntryByPath(path) : _archive->getEntryByTitle(title);
            zim::Item item = entry.getItem(true);
            if (item.getMimetype().rfind("text/html", 0) != 0) return nil;
            if (AlmanacIsNonArticleItem(item.getTitle(), item.getPath())) return nil;
            AlmanacZimHit *hit = [AlmanacZimHit new];
            hit.path = [NSString stringWithUTF8String:item.getPath().c_str()] ?: @"";
            hit.title = [NSString stringWithUTF8String:item.getTitle().c_str()] ?: hit.path;
            hit.score = 1.0f;
            return hit;
        } catch (...) {
            continue;
        }
    }
    return nil;
}

- (NSInteger)estimatedMatches:(NSString *)query {
    if (query.length == 0) return 0;
    std::lock_guard<std::mutex> turn(_searchMutex);
    try {
        if (!_archive->hasFulltextIndex()) return 0;
        std::vector<zim::Archive> archives = {*_archive};
        zim::Searcher searcher(archives);
        auto search = searcher.search(zim::Query(std::string(query.UTF8String ?: "")));
        return (NSInteger)search.getEstimatedMatches();
    } catch (const std::exception &ex) {
        NSLog(@"Almanac ZIM count error: %s", ex.what());
    }
    return 0;
}

- (nullable AlmanacZimContent *)contentAtPath:(NSString *)path {
    if (path.length == 0) return nil;
    NSArray<NSString *> *candidates = @[
        path,
        [path hasPrefix:@"/"] ? [path substringFromIndex:1] : [@"/" stringByAppendingString:path]
    ];
    for (NSString *candidate in candidates) {
        try {
            zim::Entry entry = _archive->getEntryByPath(std::string(candidate.UTF8String));
            zim::Item item = entry.getItem(true);
            AlmanacZimContent *c = [AlmanacZimContent new];
            c.path = candidate;
            c.title = [NSString stringWithUTF8String:item.getTitle().c_str()] ?: candidate;
            c.mimeType = [NSString stringWithUTF8String:item.getMimetype().c_str()] ?: @"application/octet-stream";
            auto blob = item.getData();
            c.data = [NSData dataWithBytes:blob.data() length:blob.size()];
            return c;
        } catch (...) {
            continue;
        }
    }
    return nil;
}

- (nullable NSString *)mainPagePath {
    try {
        auto item = _archive->getMainEntry().getItem(true);
        return [NSString stringWithUTF8String:item.getPath().c_str()];
    } catch (...) { return nil; }
}

- (nullable NSString *)plainTextAtPath:(NSString *)path maxChars:(NSInteger)maxChars {
    AlmanacZimContent *c = [self contentAtPath:path];
    if (!c) return nil;
    NSString *html = [[NSString alloc] initWithData:c.data encoding:NSUTF8StringEncoding];
    if (!html) return nil;
    NSError *err = nil;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"<[^>]+>"
                                                                       options:0 error:&err];
    NSString *text = [re stringByReplacingMatchesInString:html options:0 range:NSMakeRange(0, html.length) withTemplate:@" "];
    text = [text stringByReplacingOccurrencesOfString:@"\\s+" withString:@" " options:NSRegularExpressionSearch range:NSMakeRange(0, text.length)];
    text = [text stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (maxChars > 0 && (NSInteger)text.length > maxChars) {
        text = [text substringToIndex:(NSUInteger)maxChars];
    }
    return text;
}

- (NSArray<AlmanacZimHit *> *)suggest:(NSString *)query limit:(NSInteger)limit {
    NSMutableArray<AlmanacZimHit *> *hits = [NSMutableArray array];
    if (query.length == 0 || limit <= 0) return hits;
    std::lock_guard<std::mutex> turn(_searchMutex);
    try {
        zim::SuggestionSearcher sugg(*_archive);
        auto sres = sugg.suggest(std::string(query.UTF8String ?: "")).getResults(0, (int)MIN(400, limit * 4));
        for (auto it = sres.begin(); it != sres.end() && hits.count < (NSUInteger)limit; ++it) {
            if (AlmanacIsNonArticleItem(it->getTitle(), it->getPath())) continue;
            AlmanacZimHit *hit = [AlmanacZimHit new];
            hit.path = [NSString stringWithUTF8String:it->getPath().c_str()] ?: @"";
            hit.title = [NSString stringWithUTF8String:it->getTitle().c_str()] ?: hit.path;
            hit.score = 1.0f;
            [hits addObject:hit];
        }
    } catch (const std::exception &ex) {
        NSLog(@"Almanac ZIM suggest error: %s", ex.what());
    }
    return hits;
}

- (nullable NSString *)randomArticlePath {
    for (int attempt = 0; attempt < 24; attempt++) {
        try {
            zim::Entry entry = _archive->getRandomEntry();
            zim::Item item = entry.getItem(true);
            if (item.getMimetype().rfind("text/html", 0) != 0) continue;
            if (AlmanacIsNonArticle(item.getTitle())) continue;
            return [NSString stringWithUTF8String:item.getPath().c_str()];
        } catch (...) {}
    }
    return nil;
}

- (nullable NSString *)metadataNamed:(NSString *)name {
    try {
        auto value = _archive->getMetadata(std::string(name.UTF8String ?: ""));
        if (!value.empty()) return [NSString stringWithUTF8String:value.c_str()];
    } catch (...) {}
    return nil;
}

- (nullable NSData *)illustrationPNG {
    try {
        auto blob = _archive->getIllustrationItem(48).getData();
        return [NSData dataWithBytes:blob.data() length:blob.size()];
    } catch (...) {}
    return nil;
}

- (NSInteger)articleCount {
    try { return (NSInteger)_archive->getArticleCount(); } catch (...) { return 0; }
}

static BOOL AlmanacParseDouble(const std::string &s, size_t from, double *out, size_t *end) {
    const char *start = s.c_str() + from;
    char *stop = nullptr;
    double v = strtod(start, &stop);
    if (stop == start) return NO;
    *out = v;
    if (end) *end = from + (size_t)(stop - start);
    return YES;
}

/// Wikipedia: <span class="geo">43.74; -79.37</span>. Wikivoyage: data-lat="…" data-lon="…".
static BOOL AlmanacFindCoordinates(const std::string &html, double *lat, double *lon) {
    size_t at = html.find("class=\"geo\">");
    if (at != std::string::npos) {
        size_t end = 0;
        size_t from = at + 12;
        if (AlmanacParseDouble(html, from, lat, &end)) {
            size_t semi = html.find(';', end);
            if (semi != std::string::npos && semi - end < 4 && AlmanacParseDouble(html, semi + 1, lon, nullptr)) {
                return fabs(*lat) <= 90 && fabs(*lon) <= 180;
            }
        }
    }
    at = html.find("data-lat=\"");
    if (at != std::string::npos) {
        size_t lonAt = html.find("data-lon=\"", at);
        if (lonAt != std::string::npos && lonAt - at < 200 && AlmanacParseDouble(html, at + 10, lat, nullptr)
            && AlmanacParseDouble(html, lonAt + 10, lon, nullptr)) {
            return fabs(*lat) <= 90 && fabs(*lon) <= 180 && !(*lat == 0 && *lon == 0);
        }
    }
    return NO;
}

- (NSArray<AlmanacZimGeoArticle *> *)geoArticlesScanningAtMost:(NSInteger)maxArticles {
    NSMutableArray<AlmanacZimGeoArticle *> *out = [NSMutableArray array];
    NSInteger scanned = 0;
    try {
        for (const zim::Entry &entry : _archive->iterEfficient()) {
            if (scanned >= maxArticles) break;
            // Collections without coordinates (repair guides, say) give up early.
            if (scanned >= 4000 && out.count == 0) break;
            try {
                if (entry.isRedirect()) continue;
                zim::Item item = entry.getItem(false);
                if (item.getMimetype().rfind("text/html", 0) != 0) continue;
                scanned++;
                if (AlmanacIsNonArticle(item.getTitle())) continue;
                auto blob = item.getData();
                std::string html(blob.data(), blob.size());
                double lat = 0, lon = 0;
                if (!AlmanacFindCoordinates(html, &lat, &lon)) continue;
                AlmanacZimGeoArticle *geo = [AlmanacZimGeoArticle new];
                geo.path = [NSString stringWithUTF8String:item.getPath().c_str()] ?: @"";
                geo.title = [NSString stringWithUTF8String:item.getTitle().c_str()] ?: geo.path;
                geo.latitude = lat;
                geo.longitude = lon;
                [out addObject:geo];
            } catch (...) {}
        }
    } catch (const std::exception &ex) {
        NSLog(@"Almanac ZIM geo scan error: %s", ex.what());
    }
    return out;
}

@end

@implementation AlmanacZimGeoArticle
@end

@interface AlmanacZimLibrary ()
@property (nonatomic, strong) NSMutableDictionary<NSString *, AlmanacZimArchive *> *archives;
@end

@implementation AlmanacZimLibrary

+ (instancetype)shared {
    static AlmanacZimLibrary *inst;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ inst = [AlmanacZimLibrary new]; });
    return inst;
}

- (instancetype)init {
    self = [super init];
    if (self) { _archives = [NSMutableDictionary dictionary]; }
    return self;
}

- (BOOL)openPath:(NSString *)path archiveID:(NSString *)archiveID error:(NSError **)error {
    AlmanacZimArchive *a = [[AlmanacZimArchive alloc] initWithPath:path error:error];
    if (!a) return NO;
    @synchronized (self) {
        self.archives[archiveID] = a;
    }
    return YES;
}

- (void)closeArchiveID:(NSString *)archiveID {
    @synchronized (self) { [self.archives removeObjectForKey:archiveID]; }
}

- (NSArray<NSString *> *)openArchiveIDs {
    @synchronized (self) { return self.archives.allKeys; }
}

- (nullable AlmanacZimArchive *)archiveWithID:(NSString *)archiveID {
    @synchronized (self) { return self.archives[archiveID]; }
}

- (NSArray<AlmanacZimHit *> *)searchAll:(NSString *)query limit:(NSInteger)limit {
    NSMutableArray<AlmanacZimHit *> *all = [NSMutableArray array];
    NSArray<AlmanacZimArchive *> *list;
    @synchronized (self) { list = self.archives.allValues; }
    NSInteger per = MAX(1, limit);
    for (AlmanacZimArchive *a in list) {
        [all addObjectsFromArray:[a search:query limit:per]];
    }
    if ((NSInteger)all.count > limit) {
        return [all subarrayWithRange:NSMakeRange(0, (NSUInteger)limit)];
    }
    return all;
}

@end
