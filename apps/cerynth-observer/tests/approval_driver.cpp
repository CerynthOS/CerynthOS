// Fixture-only client. No action command line exists on the application itself.
// Modes: approve, deny, approve-task, approve-session, refresh-after-submit,
// list, revoke (first grant), pause:SESSION, resume:SESSION.
#include "approvals.h"
#include <QCoreApplication>
#include <QTimer>
#include <cstdio>
int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);
    if (argc != 3)
        return 1;
    Approvals client(argv[1], argv[1]);
    const QString mode = argv[2];
    bool sent = false;
    bool refreshed = false;
    const bool replay = mode == "refresh-after-submit";
    const bool command = mode == "revoke" || mode.startsWith("pause:") || mode.startsWith("resume:");
    QObject::connect(&client, &Approvals::changed, &app, [&] {
        if (client.busy())
            return;
        if (sent && replay && !refreshed) {
            refreshed = true;
            client.refresh();
            return;
        }
        if (mode == "list") {
            printf("%lld %s grants %lld paused %lld\n", (long long)client.items().size(),
                   qPrintable(client.status()), (long long)client.grants().size(),
                   (long long)client.paused().size());
            app.exit(0);
            return;
        }
        if (sent || (client.items().isEmpty() && !command)) {
            printf("%lld %s\n", (long long)client.items().size(), qPrintable(client.status()));
            app.exit(0);
            return;
        }
        sent = true;
        if (command) {
            if (mode == "revoke")
                client.revokeGrant(client.grants().value(0).toMap().value("id").toString());
            else if (mode.startsWith("pause:"))
                client.pause(mode.section(':', 1));
            else
                client.resume(mode.section(':', 1));
            if (!client.busy()) {
                puts("blocked");
                app.exit(0);
            }
            return;
        }
        const auto key = client.items().first().toMap().value("key").toString();
        const QString answer = replay ? "approve" : mode.section('-', 0, 0);
        const QString scope = mode.contains('-') && !replay ? mode.section('-', 1) : "once";
        client.submitScoped(key, answer, scope);
        client.submitScoped(key, answer, scope);
        if (!client.busy()) {
            puts("blocked");
            app.exit(0);
        }
    });
    QTimer::singleShot(0, &client, &Approvals::refresh);
    QTimer::singleShot(10000, &app, [&] { app.exit(2); });
    return app.exec();
}
