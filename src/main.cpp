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
#include <QDebug>
#include <QFileOpenEvent>
#include <QMenu>
#include <QTemporaryDir>
#include <QTime>
#include <QTimer>

#include "mainwindow.h"
#include "mycanvas.h"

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
