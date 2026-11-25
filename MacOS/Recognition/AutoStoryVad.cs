using System.Runtime.InteropServices;
using System.Text.Json;
using BetterGenshinImpact.GameTask.AutoSkip.Audio;
using Microsoft.ML.OnnxRuntime;

namespace BetterFI.Mac.Recognition;

/// <summary>通过本地管道复用 Silero 的循环状态，每次分析 32 毫秒的游戏音频。</summary>
internal static class AutoStoryVad
{
    /// <summary>读取 16 kHz 单声道 Float32 音频，输出概率、RMS 与峰值。</summary>
    public static int Run(string modelPath)
    {
        try
        {
            using var detector = new SileroVadDetector(modelPath);
            using var input = Console.OpenStandardInput();
            var samples = new float[SileroVadDetector.FrameSampleCount];
            var bytes = MemoryMarshal.AsBytes(samples.AsSpan());
            while (input.ReadByte() is var first && first >= 0)
            {
                bytes[0] = (byte)first;
                input.ReadExactly(bytes[1..]);
                double squareSum = 0;
                float peak = 0;
                foreach (var value in samples)
                {
                    squareSum += value * value;
                    peak = Math.Max(peak, Math.Abs(value));
                }
                var probability = detector.Predict(samples);
                Console.WriteLine(JsonSerializer.Serialize(new
                {
                    probability = float.IsFinite(probability) ? probability : 0,
                    rms = Math.Sqrt(squareSum / samples.Length),
                    peak
                }));
            }
        }
        finally
        {
            // 在 .NET 退出并卸载 dylib 前归还 ONNX Runtime 的本地环境。
            OrtEnv.Instance().Dispose();
        }
        return 0;
    }
}
