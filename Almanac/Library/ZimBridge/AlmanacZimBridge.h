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

@interface AlmanacZimArchive : NSObject

- (nullable instancetype)initWithPath:(NSString *)path error:(NSError **)error;
- (NSString *)title;
- (NSString *)uuidString;
- (BOOL)hasFullTextIndex;
- (NSArray<AlmanacZimHit *> *)search:(NSString *)query limit:(NSInteger)limit;
- (nullable AlmanacZimContent *)contentAtPath:(NSString *)path;
- (nullable NSString *)mainPagePath;
- (nullable NSString *)plainTextAtPath:(NSString *)path maxChars:(NSInteger)maxChars;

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
