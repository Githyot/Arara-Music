// Arara Music para iOS: o player da tela bloqueada e da Central de Controle
// (equivale ao MPRIS do Linux). Chamado pelo Rust em
// crates/arara-app/src/desktop_ios.rs.
#import <Foundation/Foundation.h>
#import <MediaPlayer/MediaPlayer.h>
#import <UIKit/UIKit.h>

typedef void (*AraraCommandCb)(int cmd, int64_t arg);
static AraraCommandCb g_cb = nullptr;

// Mesmos números de on_remote_command em desktop_ios.rs.
enum { CmdPlay = 0, CmdPause = 1, CmdPlayPause = 2, CmdStop = 3, CmdNext = 4,
       CmdPrevious = 5, CmdSeek = 6, CmdSetPosition = 7 };

static void onMain(dispatch_block_t block)
{
    if ([NSThread isMainThread])
        block();
    else
        dispatch_async(dispatch_get_main_queue(), block);
}

static void send(int cmd, int64_t arg)
{
    if (g_cb)
        g_cb(cmd, arg);
}

static NSString *str(const char *s)
{
    return s ? [NSString stringWithUTF8String:s] ?: @"" : @"";
}

extern "C" void arara_ios_nowplaying_start(AraraCommandCb cb)
{
    g_cb = cb;
    onMain(^{
        MPRemoteCommandCenter *c = [MPRemoteCommandCenter sharedCommandCenter];
        [c.playCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *) {
            send(CmdPlay, 0);
            return MPRemoteCommandHandlerStatusSuccess;
        }];
        [c.pauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *) {
            send(CmdPause, 0);
            return MPRemoteCommandHandlerStatusSuccess;
        }];
        [c.togglePlayPauseCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *) {
            send(CmdPlayPause, 0);
            return MPRemoteCommandHandlerStatusSuccess;
        }];
        [c.stopCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *) {
            send(CmdStop, 0);
            return MPRemoteCommandHandlerStatusSuccess;
        }];
        [c.nextTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *) {
            send(CmdNext, 0);
            return MPRemoteCommandHandlerStatusSuccess;
        }];
        [c.previousTrackCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *) {
            send(CmdPrevious, 0);
            return MPRemoteCommandHandlerStatusSuccess;
        }];
        [c.changePlaybackPositionCommand addTargetWithHandler:^MPRemoteCommandHandlerStatus(MPRemoteCommandEvent *e) {
            MPChangePlaybackPositionCommandEvent *p = (MPChangePlaybackPositionCommandEvent *)e;
            send(CmdSetPosition, (int64_t)(p.positionTime * 1000000.0));
            return MPRemoteCommandHandlerStatusSuccess;
        }];
    });
}

extern "C" void arara_ios_nowplaying_update(int status, const char *title, const char *artist,
                                            const char *album, const char *artPath,
                                            int64_t lengthUs, int64_t positionUs, double rate,
                                            int canNext, int canPrev)
{
    NSString *t = str(title), *a = str(artist), *al = str(album), *art = str(artPath);
    onMain(^{
        MPNowPlayingInfoCenter *center = [MPNowPlayingInfoCenter defaultCenter];
        MPRemoteCommandCenter *c = [MPRemoteCommandCenter sharedCommandCenter];
        c.nextTrackCommand.enabled = canNext != 0;
        c.previousTrackCommand.enabled = canPrev != 0;
        if (status == 0 || t.length == 0) {
            center.nowPlayingInfo = nil;
            center.playbackState = MPNowPlayingPlaybackStateStopped;
            return;
        }
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        info[MPMediaItemPropertyTitle] = t;
        info[MPMediaItemPropertyArtist] = a;
        info[MPMediaItemPropertyAlbumTitle] = al;
        info[MPMediaItemPropertyPlaybackDuration] = @(lengthUs / 1000000.0);
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = @(positionUs / 1000000.0);
        info[MPNowPlayingInfoPropertyPlaybackRate] = @(rate);
        if (art.length > 0) {
            UIImage *img = [UIImage imageWithContentsOfFile:art];
            if (img) {
                info[MPMediaItemPropertyArtwork] = [[MPMediaItemArtwork alloc]
                    initWithBoundsSize:img.size
                        requestHandler:^UIImage *(CGSize) { return img; }];
            }
        }
        center.nowPlayingInfo = info;
        center.playbackState = status == 1 ? MPNowPlayingPlaybackStatePlaying
                                           : MPNowPlayingPlaybackStatePaused;
    });
}

extern "C" void arara_ios_nowplaying_position(int64_t positionUs, double rate)
{
    onMain(^{
        MPNowPlayingInfoCenter *center = [MPNowPlayingInfoCenter defaultCenter];
        if (!center.nowPlayingInfo)
            return;
        NSMutableDictionary *info = [center.nowPlayingInfo mutableCopy];
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = @(positionUs / 1000000.0);
        info[MPNowPlayingInfoPropertyPlaybackRate] = @(rate);
        center.nowPlayingInfo = info;
    });
}

extern "C" int arara_ios_prefers_dark()
{
    __block int dark = 0;
    dispatch_block_t read = ^{
        dark = UITraitCollection.currentTraitCollection.userInterfaceStyle == UIUserInterfaceStyleDark;
    };
    if ([NSThread isMainThread])
        read();
    else
        dispatch_sync(dispatch_get_main_queue(), read);
    return dark;
}
