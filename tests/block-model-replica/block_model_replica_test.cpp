// BlockModel as Basecamp shows it: through a Qt Remote Objects replica, opened while blocks
// stream in, as when the app is reopened beside a syncing node. Qt's replica erases a removed
// row from its cache with no bounds check, and has no rows cached until its row count arrives,
// so a row removal in between crashed Basecamp (SIGSEGV in onRowsRemoved).
#include <QAbstractItemModelReplica>
#include <QRemoteObjectHost>
#include <QRemoteObjectNode>
#include <QTimer>
#include <QtTest>

#include <memory>

#include "BlockModel.h"

namespace {
QString block(int n)
{
    return QStringLiteral(R"({"header":{"id":"%1","slot":%2},"transactions":[]})")
        .arg(n, 64, 16, QLatin1Char('0'))
        .arg(n);
}
} // namespace

class BlockModelReplicaTest : public QObject
{
    Q_OBJECT

private slots:
    void freshReplicasWhileBlocksStreamIn()
    {
        BlockModel model;
        int next = 0;
        const auto add = [&] { model.appendRaw(QStringLiteral("00:00:00"), block(next++)); };
        // Past the cap, so the model is trimming as blocks arrive.
        for (int i = 0; i < 200; ++i)
            add();

        // Short: macOS caps a socket path at 103 bytes, and a nix build's $TMPDIR is long.
        const QUrl url(QStringLiteral("local:bmr%1").arg(QCoreApplication::applicationPid()));
        QRemoteObjectHost host(url);
        QCOMPARE(host.lastError(), QRemoteObjectNode::NoError);
        QVERIFY(host.enableRemoting(&model, QStringLiteral("blocks"), model.roleNames().keys()));

        // A syncing node: a block on every pass of the event loop.
        QTimer stream;
        connect(&stream, &QTimer::timeout, &model, add);
        stream.start(0);

        // Blocks that reached a replica before its row count did: the window the crash needs.
        int early = 0;
        for (int round = 0; round < 20; ++round) {
            QRemoteObjectNode node;
            QVERIFY(node.connectToNode(url));
            std::unique_ptr<QAbstractItemModelReplica> replica(
                node.acquireModel(QStringLiteral("blocks")));
            bool sized = false;
            connect(replica.get(), &QAbstractItemModel::modelReset, replica.get(),
                    [&sized] { sized = true; });
            connect(replica.get(), &QAbstractItemModel::rowsInserted, replica.get(),
                    [&sized, &early] { if (!sized) ++early; });
            QTRY_VERIFY_WITH_TIMEOUT(replica->isInitialized(), 10000);
            QTest::qWait(20);
        }
        stream.stop();
        QVERIFY2(early > 0, "no block reached a replica still waiting for its row count");

        // Once the blocks stop, a fresh replica reads the model as it is.
        QRemoteObjectNode node;
        QVERIFY(node.connectToNode(url));
        std::unique_ptr<QAbstractItemModelReplica> replica(
            node.acquireModel(QStringLiteral("blocks")));
        QTRY_VERIFY_WITH_TIMEOUT(replica->isInitialized(), 10000);
        QTRY_COMPARE_WITH_TIMEOUT(replica->rowCount(), model.rowCount(), 10000);
        QVERIFY(model.rowCount() >= 100);
    }
};

QTEST_GUILESS_MAIN(BlockModelReplicaTest)
#include "block_model_replica_test.moc"
