// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "WallpaperEngineMacTests",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(
            name: "WallpaperEngineMacTestsSupport",
            targets: ["WallpaperEngineMacTestsSupport"]
        )
    ],
    targets: [
        .target(
            name: "WallpaperEngineMacSourcesUnderTest",
            path: "Sources/WallpaperEngineMacSourcesUnderTest",
            sources: [
                "SupportedFormats.swift",
                "Geometry.swift",
                "ImageCandidateResolver.swift",
                "WallpaperImportError.swift",
                "ScalingMode.swift",
                "GSPlayback.swift",
                "PowerControlSettings.swift",
                "PerformancePolicy.swift",
                "PowerControlBindings.swift",
                "ImageLoader.swift",
                "ImageWallpaperViewModelCore.swift",
                "WallpaperRouting.swift",
                "LooseImageWallpaperSynthesis.swift",
                "ImportImagePanelConfiguration.swift",
                "WallpaperLaunchRecovery.swift",
                "CycleMode.swift",
                "PauseOnFocusLostOverride.swift",
                "PausePriority.swift",
                "ManualOverrideBehavior.swift",
                "AdvancedPreferences.swift",
                "PlaylistEntry.swift",
                "Playlist.swift",
                "PlaylistLibrary.swift",
                "PlaylistSelection.swift",
                "PlaylistPowerSignal.swift",
                "PlaylistPauseResolution.swift",
                "PlaylistTimerArithmetic.swift",
                "WorkshopCore.swift",
                "WEContentReader.swift",
                "WEPackageError.swift",
                "WEPackageReader.swift",
                "WEFolderReader.swift",
                "AssetResolver.swift",
                "AssetResolverError.swift",
                "WEContentReaderFactory.swift",
                "WETextureFormat.swift",
                "WETextureError.swift",
                "WETextureDecoder.swift",
                "WEBC3Decoder.swift",
                "WEVideoColorConversion.swift",
                "WEVectorParser.swift",
                "WESceneSettingValue.swift",
                "WEScene.swift",
                "WESceneObject.swift",
                "SceneObjectParentResolver.swift",
                "WEModelDocument.swift",
                "WEPuppetStaticMeshParser.swift",
                "WEMaterialDocument.swift",
                "WEEffectDocument.swift",
                "WPEShaderPreprocessor.swift",
                "WEShaderVaryingLinker.swift",
                "ScriptStdlib.swift",
                "ScriptTransformer.swift",
                "ScriptEngine.swift",
                "SceneDiagnostics.swift",
                "WEShaderMetadataParser.swift",
                "WEComboResolver.swift",
                "WEBlendMode.swift",
                "WECullMode.swift",
                "WEDepthTest.swift",
                "WERenderCompatibilityPolicy.swift",
                "WETextureResolution.swift",
                "WESceneTime.swift",
                "SceneFrameWorkloadDiagnostics.swift",
                "WEPropertyParser.swift",
                "HTMLStripper.swift",
                "ConditionEvaluator.swift",
                "ConditionEvaluator+Chained.swift",
                "WEPropertyStore.swift",
                "WEParticleDocument.swift",
                "WEParticleChildDocument.swift",
                "WEParticleEmitterParser.swift",
                "WEParticleInitializerParser.swift",
                "WEParticleOperatorParser.swift",
                "WESpritesheetMetadata.swift",
                "WEParticleSimulator.swift",
                "WEParticleVertexEncoder.swift",
                "WESimplexNoise.swift",
                "WEAudioSpectrumData.swift",
                "WEAudioSpectrumComputation.swift"
            ]
        ),
        .target(
            name: "WallpaperEngineMacTestsSupport",
            path: "Sources/WallpaperEngineMacTestsSupport"
        ),
        .testTarget(
            name: "WallpaperEngineMacTests",
            dependencies: [
                "WallpaperEngineMacTestsSupport",
                "WallpaperEngineMacSourcesUnderTest"
            ],
            path: "Tests/WallpaperEngineMacTests",
            swiftSettings: [
                .define("MULTI_OBJ_RENDERING_FIX_COMMIT1_LANDED"),
                .define("SCENE_USER_PROPERTY_VISIBLE_BINDING_FIX_COMMIT1_LANDED"),
                .define("SCENE_COLOR_USER_BINDING_FIX_COMMIT1_LANDED")
            ]
        )
    ]
)
