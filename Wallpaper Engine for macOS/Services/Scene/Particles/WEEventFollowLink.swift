//
//  WEEventFollowLink.swift
//  Wallpaper Engine for macOS
//
//  父 → eventfollow child 的运行时链接句柄。由
//  `Particle_EventFollow_Linker` 在 scene-load 末尾构建，挂在
//  `WELoadedParticleSystem.eventFollow`（child 端持有）。
//
//  child 通过该句柄读父 simulator 的活粒子位置作为每次 emit 的
//  spawn anchor (design.md §Algorithm.3 / §Algorithm.4)，让"打点
//  计时器"轨迹尾迹的小水珠出现在父粒子瞬时位置上。
//
//  ## Retain cycle 策略
//
//  `parentSystem` 是 `weak` —— scene 的 strong ref 持在
//  `WELoadedScene.particleSystems` 数组里；child 持本结构、本结构
//  weak 指父；parent 不感知 child（parent 没有任何字段引用 child）。
//  drop scene → 数组释放 → parent 释放 → weak ref 自动 nil
//  （Property P9 验证；Requirement 1.7）。
//
//  ## 字段
//
//  - `parentSystem`：父系统 weak ref。runtime fallback (R9.2) 用：
//    weak ref 解引用为 nil ⇒ 跳过本帧 emit、保留 accumulator 状态。
//
//  - `parentSystemSourceName`：父系统名称的诊断快照（**不**参与
//    retain）。即使 weak ref 已 nil，日志仍能识别失效的父链接来自
//    哪个系统（Requirement 12.3 fallback 日志要求 child name + reason）。
//
//  Pure Foundation type — safe to compile into the SPM test harness.
//
//  _Validates: Requirements 1.1, 1.2, 1.7, 11.4
//   (particle-eventfollow-children)._
//

import Foundation

public struct EventFollowLink {

    /// 父粒子系统的弱引用。runtime 解引用 nil ⇒ L4 fallback 路径
    /// （design.md §Fallback Matrix / Requirement 9.2）。
    public weak var parentSystem: WELoadedParticleSystem?

    /// 父系统名称的诊断快照。仅日志使用 — **不**参与 retain。
    /// weak ref 失效后此字段仍可用于 fallback 日志识别。
    public let parentSystemSourceName: String?

    public init(parentSystem: WELoadedParticleSystem, parentSystemSourceName: String?) {
        self.parentSystem = parentSystem
        self.parentSystemSourceName = parentSystemSourceName
    }
}
