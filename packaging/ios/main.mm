// Arara Music para iOS: ponto de entrada do app.
// O app inteiro (Rust + QML) vem da biblioteca estática libarara_ios.a
// (crates/arara-ios); aqui só preparamos o áudio do iOS e chamamos o Rust.
#import <AVFoundation/AVFoundation.h>
#import <UIKit/UIKit.h>
#include <execinfo.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

extern "C" int arara_main();

// Diário do app: tudo que o Qt (erros do QML), o Rust e um eventual crash
// escrevem vai para Documents/arara-diario.txt, que aparece no app Arquivos
// (Neste iPhone › Arara Music). É o jeito de ver o que deu errado num iPhone
// sem Mac.
static void onCrash(int sig)
{
    void *frames[64];
    int n = backtrace(frames, 64);
    dprintf(STDERR_FILENO, "\n*** Arara fechou com o sinal %d. Pilha:\n", sig);
    backtrace_symbols_fd(frames, n, STDERR_FILENO);
    signal(sig, SIG_DFL);
    raise(sig);
}

static void onException(NSException *e)
{
    fprintf(stderr, "\n*** Exceção Objective-C: %s: %s\n%s\n", e.name.UTF8String, e.reason.UTF8String,
            e.callStackSymbols.description.UTF8String);
}

static void startDiary()
{
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (!docs)
        return;
    NSString *path = [docs stringByAppendingPathComponent:@"arara-diario.txt"];
    if (!freopen(path.fileSystemRepresentation, "w", stderr))
        return;
    setvbuf(stderr, NULL, _IONBF, 0);
    setenv("QT_FORCE_STDERR_LOGGING", "1", 1);
    setenv("QT_MESSAGE_PATTERN", "[%{time process}] %{if-warning}AVISO %{endif}%{if-critical}ERRO %{endif}%{if-fatal}FATAL %{endif}%{message}", 0);
    if (!getenv("RUST_LOG"))
        setenv("RUST_LOG", "debug", 1);
    NSDictionary *info = NSBundle.mainBundle.infoDictionary;
    fprintf(stderr, "Arara Music %s, iOS %s, %s\n", [info[@"CFBundleShortVersionString"] UTF8String],
            UIDevice.currentDevice.systemVersion.UTF8String, NSDate.date.description.UTF8String);
    int sigs[] = { SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGFPE, SIGTRAP };
    for (int s : sigs)
        signal(s, onCrash);
    NSSetUncaughtExceptionHandler(onException);
}

int main(int argc, char *argv[])
{
    (void)argc;
    (void)argv;
    @autoreleasepool {
        startDiary();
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
