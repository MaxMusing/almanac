#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface AlmanacZimHit : NSObject
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy, nullable) NSString *snippet;
@property (nonatomic, assign) float score;
@end

@interface AlmanacZimContent : NSObject
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, copy) NSString *mimeType;
@property (nonatomic, strong) NSData *data;
@end

/// An article with coordinates, found by scanning article HTML.
@interface AlmanacZimGeoArticle : NSObject
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSString *title;
@property (nonatomic, assign) double latitude;
@property (nonatomic, assign) double longitude;
@end

@interface AlmanacZimArchive : NSObject

- (nullable instancetype)initWithPath:(NSString *)path error:(NSError **)error;
- (NSString *)title;
- (NSString *)uuidString;
- (BOOL)hasFullTextIndex;
- (NSArray<AlmanacZimHit *> *)search:(NSString *)query limit:(NSInteger)limit;
- (nullable AlmanacZimContent *)contentAtPath:(NSString *)path;
- (nullable NSString *)mainPagePath;
- (nullable NSString *)plainTextAtPath:(NSString *)path maxChars:(NSInteger)maxChars;

/// The HTML article at exactly this path or title ("Burn", "World_War_II"), following
/// redirects ("CPR" → "Cardiopulmonary resuscitation"); nil when there is none.
- (nullable AlmanacZimHit *)articleNamed:(NSString *)name NS_SWIFT_NAME(article(named:));
/// Roughly how many articles full-text search finds for `query`; 0 without a full-text index.
- (NSInteger)estimatedMatches:(NSString *)query NS_SWIFT_NAME(estimatedMatches(_:));
/// Title suggestions only (no full-text pass), for search-as-you-type.
- (NSArray<AlmanacZimHit *> *)suggest:(NSString *)query limit:(NSInteger)limit;
/// A random HTML article path, skipping category and file pages.
- (nullable NSString *)randomArticlePath;
/// ZIM metadata such as "Description", "Date", "Language"; nil when missing.
- (nullable NSString *)metadataNamed:(NSString *)name;
/// The archive's square illustration (usually 48 px PNG).
- (nullable NSData *)illustrationPNG;
- (NSInteger)articleCount;
/// Articles whose HTML carries coordinates. Stops after `maxArticles` HTML entries.
- (NSArray<AlmanacZimGeoArticle *> *)geoArticlesScanningAtMost:(NSInteger)maxArticles;

@end

@interface AlmanacZimLibrary : NSObject
+ (instancetype)shared;
- (BOOL)openPath:(NSString *)path archiveID:(NSString *)archiveID error:(NSError **)error;
- (void)closeArchiveID:(NSString *)archiveID;
- (NSArray<NSString *> *)openArchiveIDs;
- (nullable AlmanacZimArchive *)archiveWithID:(NSString *)archiveID;
- (NSArray<AlmanacZimHit *> *)searchAll:(NSString *)query limit:(NSInteger)limit;
@end

NS_ASSUME_NONNULL_END
