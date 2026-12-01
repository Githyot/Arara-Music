// Arara Music para iOS: ponto de entrada do app.
// O app inteiro (Rust + QML) vem da biblioteca estática libarara_ios.a
// (crates/arara-ios); aqui só preparamos o áudio do iOS e chamamos o Rust.
#import <AVFoundation/AVFoundation.h>

extern "C" int arara_main();

int main(int argc, char *argv[])
{
    (void)argc;
    (void)argv;
    @autoreleasepool {
        // "Playback": toca com a chave de silêncio ligada e continua com a
        // tela bloqueada (UIBackgroundModes = audio no Info.plist).
        // O afinador do Arara Cypher troca para PlayAndRecord quando abre o
        // microfone (o Qt faz isso sozinho).
        AVAudioSession *session = [AVAudioSession sharedInstance];
        NSError *error = nil;
        [session setCategory:AVAudioSessionCategoryPlayback
                        mode:AVAudioSessionModeDefault
                     options:0
                       error:&error];
        if (error)
            NSLog(@"Arara: categoria de áudio: %@", error);
        [session setActive:YES error:nil];
    }
    return arara_main();
}
