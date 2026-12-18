// Arara Music para iOS: a biblioteca do app Música (as músicas que o iTunes
// no Windows ou o Finder no Mac sincronizam com o iPhone).
//
// O Rust (crates/arara-app/src/desktop_ios.rs) pede a lista de músicas em
// JSON e a capa de cada álbum; o resto (guardar no banco, tirar as que
// sumiram) fica em arara-core/src/devicelib.rs. As músicas não são copiadas:
// o player do sistema (AVFoundation) toca direto pelo endereço
// ipod-library://item/item.m4a?id=... de cada uma.
//
// Escrito sem ARC (o projeto Xcode do CMake não liga ARC): só objetos
// "autorelease" dentro de @autoreleasepool, nada de alloc/init.
#import <MediaPlayer/MediaPlayer.h>
#import <UIKit/UIKit.h>
#include <stdlib.h>
#include <string.h>

// 0 ainda não perguntou, 1 negado, 2 restrito (controle parental), 3 liberado.
extern "C" int arara_ios_music_auth(void)
{
    switch ([MPMediaLibrary authorizationStatus]) {
    case MPMediaLibraryAuthorizationStatusAuthorized:
        return 3;
    case MPMediaLibraryAuthorizationStatusRestricted:
        return 2;
    case MPMediaLibraryAuthorizationStatusDenied:
        return 1;
    default:
        return 0;
    }
}

// Mostra o pedido do iOS ("Arara Music quer acessar a sua biblioteca") na
// primeira vez; depois só responde. `done` roda numa thread qualquer.
extern "C" void arara_ios_music_request(void (*done)(int))
{
    if ([MPMediaLibrary authorizationStatus] != MPMediaLibraryAuthorizationStatusNotDetermined) {
        done(arara_ios_music_auth());
        return;
    }
    [MPMediaLibrary requestAuthorization:^(MPMediaLibraryAuthorizationStatus status) {
        (void)status;
        done(arara_ios_music_auth());
    }];
}

static char *copyJson(id object)
{
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    if (!data)
        return NULL;
    char *out = (char *)malloc(data.length + 1);
    memcpy(out, data.bytes, data.length);
    out[data.length] = 0;
    return out;
}

static NSNumber *yearOf(MPMediaItem *item)
{
    NSDate *date = item.releaseDate;
    if (date) {
        NSInteger y = [[NSCalendar currentCalendar] component:NSCalendarUnitYear fromDate:date];
        if (y > 0)
            return @(y);
    }
    // O iTunes guarda só o ano em "year" (propriedade sem constante pública).
    id y = [item valueForProperty:@"year"];
    if ([y isKindOfClass:[NSNumber class]] && [y integerValue] > 0)
        return y;
    return (NSNumber *)[NSNull null];
}

static id orNull(id v)
{
    return v ? v : [NSNull null];
}

// {"items":[...], "protected": n, "cloud": n, "modified": t} ou NULL sem
// permissão. Libere com arara_ios_free.
extern "C" char *arara_ios_music_listing(void)
{
    if (arara_ios_music_auth() != 3)
        return NULL;
    @autoreleasepool {
        MPMediaQuery *query = [MPMediaQuery songsQuery];
        NSArray<MPMediaItem *> *all = query.items;
        NSMutableArray *items = [NSMutableArray arrayWithCapacity:all.count];
        NSInteger protectedCount = 0, cloudCount = 0;
        for (MPMediaItem *item in all) {
            NSURL *url = item.assetURL;
            // Sem endereço: ou é do Apple Music (protegida, só o app Música
            // toca) ou está só no iCloud, sem arquivo no iPhone.
            if (!url || item.hasProtectedAsset) {
                if (item.hasProtectedAsset)
                    protectedCount++;
                else if (item.isCloudItem)
                    cloudCount++;
                else
                    protectedCount++;
                continue;
            }
            NSUInteger track = item.albumTrackNumber, disc = item.discNumber;
            [items addObject:@{
                @"url": url.absoluteString,
                @"title": orNull(item.title),
                @"artist": orNull(item.artist),
                @"albumArtist": orNull(item.albumArtist),
                @"album": orNull(item.albumTitle),
                @"albumId": [NSString stringWithFormat:@"%llu", (unsigned long long)item.albumPersistentID],
                @"track": track > 0 ? @(track) : (id)[NSNull null],
                @"disc": disc > 0 ? @(disc) : (id)[NSNull null],
                @"year": yearOf(item),
                @"durationMs": @((long long)(item.playbackDuration * 1000.0)),
                @"genre": orNull(item.genre),
                @"composer": orNull(item.composer),
                @"explicit": @(item.isExplicitItem),
                @"added": @((long long)(item.dateAdded ? item.dateAdded.timeIntervalSince1970 : 0)),
            }];
        }
        NSDate *modified = [MPMediaLibrary defaultMediaLibrary].lastModifiedDate;
        return copyJson(@{
            @"items": items,
            @"protected": @(protectedCount),
            @"cloud": @(cloudCount),
            @"modified": @(modified ? modified.timeIntervalSince1970 : 0),
        });
    }
}

// Quando a biblioteca muda (sincronizou com o iTunes, apagou uma música).
extern "C" double arara_ios_music_modified(void)
{
    if (arara_ios_music_auth() != 3)
        return 0;
    NSDate *modified = [MPMediaLibrary defaultMediaLibrary].lastModifiedDate;
    return modified ? modified.timeIntervalSince1970 : 0;
}

// A capa de um álbum (pelo albumId da lista) em JPEG, ou NULL.
extern "C" unsigned char *arara_ios_music_artwork(const char *albumId, size_t *len)
{
    *len = 0;
    if (arara_ios_music_auth() != 3 || !albumId)
        return NULL;
    @autoreleasepool {
        unsigned long long pid = strtoull(albumId, NULL, 10);
        MPMediaQuery *query = [MPMediaQuery songsQuery];
        [query addFilterPredicate:[MPMediaPropertyPredicate predicateWithValue:@(pid)
                                                                  forProperty:MPMediaItemPropertyAlbumPersistentID]];
        for (MPMediaItem *item in query.items) {
            MPMediaItemArtwork *art = item.artwork;
            if (!art)
                continue;
            UIImage *image = [art imageWithSize:CGSizeMake(800, 800)];
            if (!image)
                continue;
            NSData *jpeg = UIImageJPEGRepresentation(image, 0.9);
            if (!jpeg.length)
                continue;
            unsigned char *out = (unsigned char *)malloc(jpeg.length);
            memcpy(out, jpeg.bytes, jpeg.length);
            *len = jpeg.length;
            return out;
        }
    }
    return NULL;
}

// Avisa o Rust quando a biblioteca do app Música muda com o Arara aberto.
extern "C" void arara_ios_music_watch(void (*changed)(void))
{
    static void (*callback)(void) = NULL;
    if (callback)
        return;
    callback = changed;
    dispatch_async(dispatch_get_main_queue(), ^{
        [[MPMediaLibrary defaultMediaLibrary] beginGeneratingLibraryChangeNotifications];
        [[NSNotificationCenter defaultCenter] addObserverForName:MPMediaLibraryDidChangeNotification
                                                          object:nil
                                                           queue:nil
                                                      usingBlock:^(NSNotification *note) {
                                                          (void)note;
                                                          callback();
                                                      }];
    });
}

extern "C" void arara_ios_free(void *p)
{
    free(p);
}
