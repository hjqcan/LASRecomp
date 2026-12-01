# The name at the front of a download's file name (sourced: dist_name <version>): "ReAwakening" for every build
# (GitHub: ReAwakening-...). Nightlies were LAS Recomp- (LAS.Recomp-...) before the rename; tools/nightly_publish.sh
# also puts each one up under that name for a while, for the builds that only look for it. Inside the files nothing
# changes: lasrecomp, the data folder, the Windows zip's "LAS Recomp" folder (runtime/update.cpp unpacks that one).
dist_name() {
    echo "ReAwakening"
}
