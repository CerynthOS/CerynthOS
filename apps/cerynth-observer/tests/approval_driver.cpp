// Fixture-only client. No action command line exists on the application itself.
#include "approvals.h"
#include <QCoreApplication>
#include <QTimer>
#include <cstdio>
int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);
    if (argc != 3)
        return 1;
    Approvals client(argv[1], argv[1]);
    bool sent = false;
    bool refreshed = false;
    const bool replay = QString(argv[2]) == "refresh-after-submit";
    QObject::connect(&client, &Approvals::changed, &app, [&] {
        if (client.busy())
            return;
        if (sent && replay && !refreshed) {
            refreshed = true;
            client.refresh();
            return;
        }
        if (sent || client.items().isEmpty() || QString(argv[2]) == "list") {
            printf("%lld %s\n", (long long)client.items().size(), qPrintable(client.status()));
            app.exit(0);
            return;
        }
        sent = true;
        const auto key = client.items().first().toMap().value("key").toString();
        const QString answer = replay ? "approve" : argv[2];
        client.submit(key, answer);
        client.submit(key, answer);
        if (!client.busy()) {
            puts("blocked");
            app.exit(0);
        }
    });
    QTimer::singleShot(0, &client, &Approvals::refresh);
    QTimer::singleShot(10000, &app, [&] { app.exit(2); });
    return app.exec();
}
