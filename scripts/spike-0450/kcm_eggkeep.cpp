// Spike 0450, never shipped: the smallest System Settings module (KCM) of Eggkeep. All it
// does is be the plugin KCMUtils loads; the page is QML in the resources (qrc:/kcm/kcm_eggkeep/).
#include <KPluginFactory>
#include <KQuickConfigModule>

class EggkeepKcm : public KQuickConfigModule
{
    Q_OBJECT
public:
    EggkeepKcm(QObject *parent, const KPluginMetaData &data)
        : KQuickConfigModule(parent, data)
    {
        setButtons(NoAdditionalButton);
    }
};

K_PLUGIN_CLASS_WITH_JSON(EggkeepKcm, "kcm_eggkeep.json")

#include "kcm_eggkeep.moc"
