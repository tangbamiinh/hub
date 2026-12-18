-dontwarn com.gemalto.jp2.**
-dontwarn com.tom_roush.pdfbox.filter.JPXFilter

# Shizuku user service: the Shizuku server loads ShizukuShellService by class
# name from the APK, outside the app process. Without these rules R8 renames
# the class and the AIDL stub and bindUserService fails.
-keep class com.psyche.kelivo.shizuku.** { *; }
