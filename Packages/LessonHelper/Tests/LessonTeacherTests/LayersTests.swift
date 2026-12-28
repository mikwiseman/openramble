import MLX
import Testing

@testable import LessonTeacher

struct LayersTests {
    @Test(arguments: [DType.float32, .float16])
    func packedAndOpenTablesGiveTheSame(type: DType) {
        let table = sin(MLXArray(0..<(4 * 128)).reshaped(4, 128) * Float(0.37))
        let (weight, scales, biases) = quantized(table, groupSize: 64, bits: 8)
        let packing = Shape.Packing(groupSize: 64, bits: 8)
        let bias = MLXArray([1, 2, 3, 4] as [Float]).asType(type)
        let packed = Linear(
            weight: weight, scales: scales.asType(type), biases: biases!.asType(type), bias: bias, packing: packing)
        let open = Linear(weight: table.asType(type), scales: nil, biases: nil, bias: bias, packing: packing)
        let x = cos(MLXArray(0..<(3 * 128)).reshaped(3, 128) * Float(0.11)).asType(type)
        #expect(packed(x).dtype == type && open(x).dtype == type)
        #expect(abs(packed(x) - open(x)).max().item(Float.self) < 0.1)
        let rows = MLXArray([2, 0])
        #expect(packed.rows(rows).shape == [2, 128] && packed.rows(rows).dtype == type)
        #expect(abs(packed.rows(rows) - open.rows(rows)).max().item(Float.self) < 0.01)
    }

    @Test func norm() {
        let norm = Norm(weight: MLXArray([1, 1, 2, 1] as [Float]), bias: MLXArray([0, 0, 0, 5] as [Float]))
        let out = norm(MLXArray([1, 2, 3, 6] as [Float]).reshaped(1, 4)).asArray(Float.self)
        for (value, expected) in zip(out, [-1.0690447, -0.5345224, 0, 6.6035672] as [Float]) {
            #expect(abs(value - expected) < 1e-4)
        }
    }

    @Test func halfFloatsStayHalf() {
        let x = MLXArray([-1, 0, 1] as [Float]).asType(.float16)
        #expect(gelu(x).dtype == .float16)
        #expect(abs(gelu(x)[2].item(Float.self) - 0.8413447) < 1e-3)
    }
}
