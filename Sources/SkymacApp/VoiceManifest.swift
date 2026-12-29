/// The natural voices' files, from Hugging Face's FluidInference/pocket-tts-coreml at one commit. Made from a copy whose
/// sizes and hashes were compared with what Hugging Face says at that commit. Voices that are not offered are left out.
extension VoiceFiles {
    nonisolated static let source = "FluidInference/pocket-tts-coreml"
    nonisolated static let commit = "c2e998e269e4d4b51f74061faddb8450cd8f9a9a"

    nonisolated static let manifest: [VoiceFile] = [
        VoiceFile("v2.1/english_2026-10/constants_bin/alba.safetensors", 6244152, "5850f417028fb2bf6de31e5e395e56ee7a21ac0e52ef31aebd4a6a2847d72e9c"),
        VoiceFile("v2.1/english_2026-10/constants_bin/anna.safetensors", 7620408, "626a19a37e3cbf5cac1e6893748c3f0dd2081b26b1ce787ae0deb42cb1ddb7f6"),
        VoiceFile("v2.1/english_2026-10/constants_bin/bos_before_voice.bin", 4096, "2d05b90a2dd5dfb42f0bbb9a9b2b591f0b5a8b64d7458b93811b3c464d7c266f"),
        VoiceFile("v2.1/english_2026-10/constants_bin/bos_emb.bin", 128, "993398e25df91902674eff02af42bf0a99eddfe5d6bc064d083484360974ce19"),
        VoiceFile("v2.1/english_2026-10/constants_bin/charles.safetensors", 6195000, "007c66f069aa3a564139974e5d4e1e1902ae95d91e76963bee64f4309a75cf8f"),
        VoiceFile("v2.1/english_2026-10/constants_bin/eve.safetensors", 6145848, "4444e6c2671a068ce385bba95fa6dd079e6432e51979ad1bfccd48d618363412"),
        VoiceFile("v2.1/english_2026-10/constants_bin/george.safetensors", 5900088, "566330f66e20f95efd4fbea1e399e26dd84cf8e3ab1606e0114604e473dbc9fd"),
        VoiceFile("v2.1/english_2026-10/constants_bin/jane.safetensors", 7325496, "f802b7b0ce91578dc5448e1cdf4827695e64a34cc6b2f95989dc335082522887"),
        VoiceFile("v2.1/english_2026-10/constants_bin/marius.safetensors", 6244152, "05621a1fa88bfe110063dd6fd206d0262891e374a36a04edc309317e961f14c9"),
        VoiceFile("v2.1/english_2026-10/constants_bin/mary.safetensors", 5949240, "fc75f7c7cefa8c0b1957ac564037dfaac053dd067ceeffff27982f87314b5a35"),
        VoiceFile("v2.1/english_2026-10/constants_bin/michael.safetensors", 7128888, "9f6538650ed3b664ab847d05244f51f04db22ce7ea00e2b285f51d91d6308ce0"),
        VoiceFile("v2.1/english_2026-10/constants_bin/paul.safetensors", 6833976, "940ebd4c051aec0a9f7802f5ba36f3265be68029f5ae01c4b1322d50cfb4e03d"),
        VoiceFile("v2.1/english_2026-10/constants_bin/speaker_proj_weight.bin", 131072, "1c19babcf1e659cce6aa8d850a83c56b53f5472ada32addf9d3b3cb678be49ad"),
        VoiceFile("v2.1/english_2026-10/constants_bin/stuart_bell.safetensors", 5064504, "5f1131db588c711127179a65f9eaaeb23b1ff0f5d460352e066c447858abdeb8"),
        VoiceFile("v2.1/english_2026-10/constants_bin/text_embed_table.bin", 16388096, "337f52cc1fe1ce97a2dd17c33b1f5bbb11f0950625cceb6642a45f3e3d2574e5"),
        VoiceFile("v2.1/english_2026-10/constants_bin/tokenizer.model", 59339, "d461765ae179566678c93091c5fa6f2984c31bbe990bf1aa62d92c64d91bc3f6"),
        VoiceFile("v2.1/english_2026-10/constants_bin/vera.safetensors", 6686520, "fe136ebb9c88b65803e73ab8fc04fcc7faaa5aa790559bdab3d2382826eea44a"),
        VoiceFile("v2.1/english_2026-10/mimi_decoder.mlmodelc/analytics/coremldata.bin", 243, "be4199b44838e2fb199bb44b7649531d28fe847a1a6633fd9f8ca89576c5a7f8"),
        VoiceFile("v2.1/english_2026-10/mimi_decoder.mlmodelc/coremldata.bin", 1777, "9d8644e2caad1513153ac28f1ba8090fcd2facdbd5d2621bf8016186fa932bf8"),
        VoiceFile("v2.1/english_2026-10/mimi_decoder.mlmodelc/metadata.json", 16844, "aaca1b55b078095e72ee4826a94297fc070526d9f4cd3507464e7f2afaa73376"),
        VoiceFile("v2.1/english_2026-10/mimi_decoder.mlmodelc/model.mil", 107403, "f7176b3b3d800de308ac01cb83d1f3e9b555e70b44d299efd4a21c9c27eecc16"),
        VoiceFile("v2.1/english_2026-10/mimi_decoder.mlmodelc/weights/weight.bin", 41768256, "c93d182f9ad8c1042ec8302093aabb4e310d76616932dd12720e03b5d07f7c64"),
        VoiceFile("v2.1/english_2026-10/pocket_state.mlmodelc/analytics/coremldata.bin", 243, "8fc8ca56b2c3b2e3e7dd4ac369553a90a347f5354bdad11cd7ed304d63789eff"),
        VoiceFile("v2.1/english_2026-10/pocket_state.mlmodelc/coremldata.bin", 1803, "1456d4527ccaf2580fc7000b4af83429e9fb370f9ee3d092a3b7362474817f52"),
        VoiceFile("v2.1/english_2026-10/pocket_state.mlmodelc/model.mil", 595017, "856bae86839e1cef88f872c32cb50947e6cf868f2ecfacb7eb6ecc07aeb873f8"),
        VoiceFile("v2.1/english_2026-10/pocket_state.mlmodelc/weights/weight.bin", 170151872, "068b3f599fb93b97f63ff747e78f694e16a31e50b0453cb045aa802779cb3c86"),
        VoiceFile("encoder_recover_pinv.bin", 131072, "45f5dd6690b45600d780cde86878a935502c3fa101bbff5d06ac4499ec9e3b8d"),
    ]
}
