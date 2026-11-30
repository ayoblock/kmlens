# Kmlens R8 规则：随 JS 桥（R2）细化；@JavascriptInterface 方法及回调承载类不得混淆
-keepclassmembers class com.kmlens.app.MainActivity$Bridge {
    @android.webkit.JavascriptInterface <methods>;
}
-keep class com.kmlens.domain.** { *; }
