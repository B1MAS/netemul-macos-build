/****************************************************************************************
** NetEmul - program for simulating computer networks.
** Copyright © 2009 Semenov Pavel and Omilaeva Anastasia
**
** NetEmul is free software; you can redistribute it and/or
** modify it under the terms of the GNU Lesser General Public
** License as published by the Free Software Foundation; either
** version 2.1 of the License, or (at your option) any later version.
**
** NetEmul is distributed in the hope that it will be useful,
** but WITHOUT ANY WARRANTY; without even the implied warranty of
** MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the GNU
** Lesser General Public License for more details.
**
** You should have received a copy of the GNU Lesser General Public
** License along with the NetEmul; if not, write to the Free
** Software Foundation, Inc., 59 Temple Place, Suite 330, Boston, MA
** 02111-1307 USA.
****************************************************************************************/
#include <QApplication>
#include <QAbstractButton>
#include <QAction>
#include <QDebug>
#include <QFile>
#include <QFileOpenEvent>
#include <QMenu>
#include <QMessageBox>
#include <QTemporaryDir>
#include <QTime>
#include <QTimer>

#include "appsetting.h"
#include "dhcpclientprogram.h"
#include "dhcpserverprogram.h"
#include "mainwindow.h"
#include "mycanvas.h"
#include "ripprogram.h"
#include "routemodel.h"
#include "smartdevice.h"
#include "tcpsocket.h"

namespace {

class NetEmulApplication : public QApplication
{
public:
    using QApplication::QApplication;

    MainWindow *window = nullptr;
    QString initialProject;

protected:
    bool event(QEvent *event) override
    {
        if (event->type() != QEvent::FileOpen)
            return QApplication::event(event);

        const QString path = static_cast<QFileOpenEvent *>(event)->file();
        if (path.isEmpty())
            return false;
        if (window)
            window->openProject(path);
        else
            initialProject = path;
        return true;
    }
};

int checkProject(const QString &path)
{
    QMenu menu;
    MyCanvas scene(&menu);
    QTemporaryDir directory;
    const bool binary = path.endsWith(".net", Qt::CaseInsensitive);
    const QString copy = directory.filePath(binary ? "roundtrip.net" : "roundtrip.xml");
    if (!directory.isValid()
        || (binary ? scene.openScene(path) : scene.openSceneXml(path)) != MyCanvas::OPEN_OK) {
        qCritical().noquote() << "Could not read" << path;
        return 1;
    }

    scene.stop();
    const int devices = scene.devicesCount();
    const int cables = scene.cablesCount();
    if ((binary ? scene.saveScene(copy) : scene.saveSceneXml(copy)) != MyCanvas::OPEN_OK
        || (binary ? scene.openScene(copy) : scene.openSceneXml(copy)) != MyCanvas::OPEN_OK
        || scene.devicesCount() != devices || scene.cablesCount() != cables) {
        qCritical().noquote() << "Project round trip failed for" << path;
        return 1;
    }

    qInfo().noquote() << "Project round trip passed:" << devices << "devices,"
                      << cables << "cables -" << path;
    return 0;
}

int checkProjectSwitch(const QString &path)
{
    QCoreApplication::setAttribute(Qt::AA_DontUseNativeDialogs);
    MainWindow window;
    auto *canvas = window.findChild<MyCanvas *>();
    window.show();
    if (!window.openProject(path))
        return 1;

    bool canOpen = false;
    for (QAction *action : window.findChildren<QAction *>()) {
        if (action->shortcut() == QKeySequence(QKeySequence::Open) && action->isEnabled())
            canOpen = true;
    }
    if (!canOpen) {
        qCritical() << "Open is disabled with a project loaded";
        return 1;
    }

    QTemporaryDir directory;
    const QString project = directory.filePath("edited.net");
    const QString broken = directory.filePath("broken.net");
    QFile input(path);
    QFile truncated(broken);
    if (!directory.isValid() || !input.open(QIODevice::ReadOnly)
        || !truncated.open(QIODevice::WriteOnly))
        return 1;
    const QByteArray bytes = input.readAll();
    if (truncated.write(bytes.left(bytes.size() / 2)) <= 0)
        return 1;
    truncated.close();
    if (canvas->saveScene(project) != MyCanvas::OPEN_OK || !window.openProject(project))
        return 1;

    const int devices = canvas->devicesCount();
    const int annotations = canvas->textItems().size();
    canvas->addNote(5, 6)->setPlainText("Check saved changes");
    const auto answer = [&window](QMessageBox::StandardButton button) {
        QTimer::singleShot(0, &window, [button] {
            auto *dialog = qobject_cast<QMessageBox *>(QApplication::activeModalWidget());
            if (dialog && dialog->button(button))
                dialog->button(button)->click();
            else if (dialog)
                dialog->reject();
        });
    };

    answer(QMessageBox::Cancel);
    if (window.openProject(path) || window.file() != project || !canvas->isModified())
        return 1;
    answer(QMessageBox::Discard);
    // Close the error dialog that opens after accepting the discard prompt.
    QTimer::singleShot(0, &window, [&answer] { answer(QMessageBox::Ok); });
    if (window.openProject(broken) || window.file() != project || !canvas->isModified()
        || canvas->devicesCount() != devices || canvas->textItems().size() != annotations + 1)
        return 1;
    answer(QMessageBox::Save);
    if (!window.openProject(path) || window.file() != path || canvas->isModified()
        || canvas->textItems().size() != annotations || !window.openProject(project)
        || canvas->textItems().size() != annotations + 1)
        return 1;
    canvas->addNote(8, 6)->setPlainText("Discard this change");
    answer(QMessageBox::Discard);
    if (!window.openProject(path) || !window.openProject(project)
        || canvas->textItems().size() != annotations + 1)
        return 1;

    qInfo() << "Project switching passed: Open shortcut, Cancel, invalid file, Save, Discard";
    return 0;
}

int checkSimulation()
{
    AppSetting::defaultNums();
    QMenu menu;
    MyCanvas scene(&menu);
    auto *client = qobject_cast<SmartDevice *>(scene.addComputer(2, 4));
    auto *left = qobject_cast<SmartDevice *>(scene.addRouter(5, 4));
    auto *right = qobject_cast<SmartDevice *>(scene.addRouter(8, 4));
    auto *destination = qobject_cast<SmartDevice *>(scene.addComputer(11, 4));
    const QString mask = "255.255.255.0";
    const QString clientAddress = "192.168.10.100";
    const QString clientGateway = "192.168.10.1";
    const QString destinationAddress = "192.168.20.2";
    const auto configure = [&mask](SmartDevice *device, const QString &port, const QString &ip) {
        device->setIp(port, ip);
        device->setMask(port, mask);
    };
    configure(left, "LAN1", clientGateway);
    configure(left, "LAN2", "10.20.0.1");
    configure(right, "LAN1", "10.20.0.2");
    configure(right, "LAN2", "192.168.20.1");
    configure(destination, "eth0", destinationAddress);
    scene.addConnection(client, left, "eth0", "LAN1");
    scene.addConnection(left, right, "LAN2", "LAN1");
    scene.addConnection(right, destination, "LAN2", "eth0");
    destination->setGateway("192.168.20.1");

    for (SmartDevice *router : {left, right}) {
        router->setRouter(true);
        auto *rip = new RipProgram;
        router->addProgram(rip);
        rip->setEnable(true);
    }
    auto *server = new DhcpServerProgram;
    left->addProgram(server);
    server->setEnable(true);
    auto *pool = server->daemonOf(left->adapter("LAN1"));
    if (!pool) {
        qCritical() << "DHCP server could not bind to LAN1";
        return 1;
    }
    pool->setBeginIp(clientAddress);
    pool->setEndIp("192.168.10.110");
    pool->setMask(mask);
    pool->setGateway(clientGateway);
    pool->setDynamic(true);
    pool->setTurnOn(true);
    auto *dhcp = new DhcpClientProgram;
    client->addProgram(dhcp);
    dhcp->setEnable(true);
    dhcp->observeInterface("eth0", true);

    for (int tick = 0; tick < 600; ++tick)
        scene.ticTime();
    if (client->ipaddress("eth0") != clientAddress || client->adapter("eth0")->mask().toString() != mask
        || client->gatewayString() != clientGateway) {
        qCritical() << "DHCP lease incorrect:" << client->ipaddress("eth0")
                    << client->adapter("eth0")->mask().toString() << client->gatewayString();
        return 1;
    }
    const RouteRecord *outbound = left->routeModel()->recordAt(IpAddress(destinationAddress));
    const RouteRecord *inbound = right->routeModel()->recordAt(IpAddress(clientAddress));
    if (!outbound || outbound->mode != RouteModel::ripMode || outbound->gateway != IpAddress("10.20.0.2")
        || !inbound || inbound->mode != RouteModel::ripMode || inbound->gateway != IpAddress("10.20.0.1")) {
        qCritical() << "RIP did not install routes in both directions";
        return 1;
    }

    const QByteArray payload = QByteArray(1024, 'A') + QByteArray(1024, 'B');
    QMap<quint32, QByteArray> received;
    bool acknowledged = false;
    auto *socket = static_cast<TcpSocket *>(client->openSocket(SmartDevice::USER_PORT, SmartDevice::TCP));
    QObject::connect(socket, &TcpSocket::writeEnd, &scene, [&] { acknowledged = true; });
    QObject::connect(destination->adapter("eth0"), &Interface::receivedPacket, &scene, [&](const IpPacket &packet) {
        if (packet.upProtocol() != IpPacket::tcp || packet.receiver() != IpAddress(destinationAddress)
            || packet.sender() != IpAddress(clientAddress))
            return;
        const TcpPacket segment(packet.unpack());
        if (!segment.unpack().isEmpty())
            received.insert(segment.sequence(), segment.unpack());
    });
    socket->write(destinationAddress, SmartDevice::USER_PORT, payload);
    for (int tick = 0; tick < 500 && !acknowledged; ++tick)
        scene.ticTime();
    QByteArray delivered;
    for (const QByteArray &segment : received)
        delivered += segment;
    if (!acknowledged || delivered != payload) {
        qCritical() << "TCP delivery failed:" << delivered.size() << "bytes, acknowledged:" << acknowledged;
        return 1;
    }

    qInfo() << "Simulation passed: DHCP address, mask and gateway; RIP routes; TCP payload and ACK";
    return 0;
}

} // namespace

int main(int argc, char *argv[])
{
    NetEmulApplication app(argc, argv);
    QCoreApplication::setApplicationName("NetEmul");
    QCoreApplication::setApplicationVersion("0.9.6");
    Q_INIT_RESOURCE(netemul);
    qsrand(QTime(0, 0).secsTo(QTime::currentTime()));

    const QStringList args = app.arguments();
    if (args.size() == 2 && args.at(1) == "--version") {
        qInfo().noquote() << "NetEmul" << QCoreApplication::applicationVersion();
        return 0;
    }
    if (args.size() == 3 && args.at(1) == "--check-project")
        return checkProject(args.at(2));
    if (args.size() == 3 && args.at(1) == "--check-project-switch")
        return checkProjectSwitch(args.at(2));
    if (args.size() == 2 && args.at(1) == "--check-simulation") {
        qsrand(1);
        return checkSimulation();
    }

    MainWindow window;
    window.show();
    if (args.size() == 2 && args.at(1) == "--check-startup")
        QTimer::singleShot(300, &app, [] { QCoreApplication::quit(); });
    if (!app.initialProject.isEmpty())
        window.openProject(app.initialProject);
    else if (args.size() == 2 && !args.at(1).startsWith("-"))
        window.openProject(args.at(1));

    app.window = &window;
    const int result = app.exec();
    app.window = nullptr;
    return result;
}
