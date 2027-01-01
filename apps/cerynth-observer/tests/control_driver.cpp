// Fixture-only client for the session controller. Usage:
//   control-test DIR launch NAME HARNESS WORKSPACE COMMAND MODEL PROMPT [BUDGET_JSON]
//   control-test DIR stop|cleanup SESSION
//   control-test DIR terminal SESSION LINE   (attach, send LINE, print output)
//   control-test - plain                     (strip escapes from stdin)
#include "controller.h"
#include <QCoreApplication>
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QTimer>
#include <cstdio>

int main(int argc, char **argv) {
    QCoreApplication app(argc, argv);
    if (argc < 3)
        return 1;
    const QString mode = argv[2];
    if (mode == "plain") {
        QFile in;
        if (!in.open(stdin, QIODevice::ReadOnly))
            return 1;
        fputs(qPrintable(Controller::plain(QString::fromUtf8(in.readAll()))), stdout);
        return 0;
    }
    Controller client(argv[1]);
    auto finish = [&] {
        printf("%s\n", qPrintable(client.status()));
        app.exit(0);
    };
    QObject::connect(&client, &Controller::changed, &app, [&] {
        if (!client.busy() && mode != "terminal")
            finish();
    });
    QObject::connect(&client, &Controller::launched, &app,
                     [](const QString &id) { printf("session %s\n", qPrintable(id)); });
    if (mode == "launch" && (argc == 9 || argc == 10)) {
        // Optional 10th argument: budget as JSON, e.g. {"priority":"high","memoryMiB":"512"}.
        const auto budget =
            argc == 10 ? QJsonDocument::fromJson(argv[9]).object().toVariantMap() : QVariantMap{};
        QTimer::singleShot(0, &client, [&, budget] {
            client.launch(argv[3], argv[4], argv[5], argv[6], argv[7], argv[8], budget);
        });
    } else if ((mode == "stop" || mode == "cleanup") && argc == 4) {
        QTimer::singleShot(0, &client, [&] {
            mode == "stop" ? client.stop(argv[3]) : client.cleanup(argv[3]);
            if (!client.busy())
                finish();
        });
    } else if (mode == "terminal" && argc == 5) {
        QTimer::singleShot(0, &client, [&] {
            client.attach(argv[3]);
            client.send(argv[4]);
        });
        QTimer::singleShot(2500, &app, [&] {
            printf("%s\n---\n%s", qPrintable(client.terminalStatus()), qPrintable(client.terminal()));
            app.exit(0);
        });
    } else {
        return 1;
    }
    QTimer::singleShot(25000, &app, [&] { app.exit(2); });
    return app.exec();
}
