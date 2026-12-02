// :domain 纯 Kotlin 层——覆盖率根基，禁 Android 依赖
plugins {
    kotlin("jvm")
    jacoco
}

kotlin { jvmToolchain(21) }

dependencies {
    implementation("org.jetbrains.kotlinx:kotlinx-serialization-json:1.7.3") // R34：TopoJSON/ESRIJSON 解析（parseToJsonElement 遍历，无需编译插件）
    testImplementation("junit:junit:4.13.2")
}

tasks.test {
    useJUnit()
    finalizedBy(tasks.jacocoTestReport)
}

tasks.jacocoTestReport {
    dependsOn(tasks.test)
    reports { xml.required.set(true); html.required.set(false) }
}

// coverageGate：domain 行覆盖率 ≥ 70%（决策 D9）
val coverageGate = tasks.register("coverageGate") {
    group = "verification"
    description = "Domain 层行覆盖率门禁 (>=70%)"
    dependsOn(tasks.jacocoTestReport)
    doLast {
        val report = tasks.jacocoTestReport.get().reports.xml.outputLocation.get().asFile
        if (!report.exists()) throw GradleException("JaCoCo 报告不存在: $report")
        val xml = report.readText()
        val lineRe = Regex("""counter type="LINE" missed="(\d+)" covered="(\d+)"""")
        val total = lineRe.findAll(xml).fold(0 to 0) { acc, m ->
            Pair(acc.first + m.groupValues[1].toInt(), acc.second + m.groupValues[2].toInt())
        }
        val (missed, covered) = total
        if (missed + covered == 0) throw GradleException("覆盖率数据为空")
        val ratio = covered.toDouble() / (missed + covered)
        val pct = "%.1f".format(ratio * 100)
        println("coverageGate: 行覆盖率 $pct% (covered=$covered missed=$missed)")
        if (ratio < 0.70) throw GradleException("coverageGate 失败：行覆盖率 $pct% < 70%")
    }
}

tasks.assemble { dependsOn(coverageGate) }
