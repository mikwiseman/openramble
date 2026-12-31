@testable import DictationCore
import XCTest

final class RussianAddressesTests: XCTestCase {
    private func write(_ text: String) -> String { RussianAddresses.write(text) }

    func testWritesAnEmailAddressSaidInRussian() {
        XCTAssertEqual(write("Напиши на почту анна собака джимейл точка ком."), "Напиши на почту anna@gmail.com.")
        XCTAssertEqual(write("Мой адрес иван точка петров собака яндекс точка ру"), "Мой адрес ivan.petrov@yandex.ru")
        XCTAssertEqual(write("Мой адрес иван.петров собака яндекс.ру"), "Мой адрес ivan.petrov@yandex.ru")
        XCTAssertEqual(write("Резюме на эйчар собака компания .ру"), "Резюме на hr@kompaniya.ru")
        XCTAssertEqual(
            write("Почта мик нижнее подчёркивание вайзман собака гмейл точка ком"),
            "Почта mik_vayzman@gmail.com"
        )
        XCTAssertEqual(write("Пиши на саппорт собакаэпл.ком"), "Пиши на support@apple.com")
        XCTAssertEqual(write("Пиши на инфо собака мейл точка нет"), "Пиши на info@mail.net")
    }

    func testWritesALinkSaidInRussian() {
        XCTAssertEqual(write("Сайт называется Озон точка ру"), "Сайт называется ozon.ru")
        XCTAssertEqual(write("Сайт называется озон.ру."), "Сайт называется ozon.ru.")
        XCTAssertEqual(write("Документация на докс точка питон точка орг"), "Документация на docs.python.org")
        XCTAssertEqual(write("Открой гитхаб точка ком слэш опенрамбл"), "Открой github.com/openramble")
        XCTAssertEqual(write("Открой https двоеточие слэш слэш гугл точка ком"), "Открой https://google.com")
        XCTAssertEqual(write("Сервер на локалхост двоеточие 3000 слэш апи"), "Сервер на localhost:3000/api")
        XCTAssertEqual(write("Сервер на локахост: 3000."), "Сервер на localhost:3000.")
        XCTAssertEqual(
            write("Сервер на Local Host двоеточие 3000 slash апи slash users"), "Сервер на localhost:3000/api/users")
        XCTAssertEqual(write("Это наш local host и всё"), "Это наш local host и всё")
        XCTAssertEqual(write("Адрес 192.168.1.20 двоеточие 8080"), "Адрес 192.168.1.20:8080")
        XCTAssertEqual(write("Зайди на президент точка рф"), "Зайди на президент.рф")
    }

    func testWritesAHandle() {
        XCTAssertEqual(write("Мой ник в телеграме собака мик."), "Мой ник в телеграме @mik.")
        XCTAssertEqual(write("Ник собака мик подчёркивание вайзман"), "Ник @mik_vayzman")
    }

    func testLeavesOrdinaryWords() {
        for text in [
            "Это точка ру.",
            "Моя собака лает.",
            "Начальная точка из списка.",
            "Я сказал точка нет.",
            "Сайт точка ру",
            "Собака мик пришла домой.",
            "Пришли сюда собака",
            "Сервер на локалхост",
            "Напиши `озон точка ру` в коде",
            "Купив на озон точка ру, і все.",
            "Send it to anna at gmail.com",
        ] {
            XCTAssertEqual(write(text), text)
        }
    }

    /// The whole pipeline: spoken punctuation leaves the dots of an address.
    func testThePipelineWritesAddresses() {
        XCTAssertEqual(
            TextPipeline().process("мой адрес иван точка Петров собака яндекс точка ру").text,
            "Мой адрес ivan.petrov@yandex.ru"
        )
        XCTAssertEqual(
            TextPipeline().process("сервер запущен на локалхост двоеточие 3000").text,
            "Сервер запущен на localhost:3000"
        )
    }

    func testThePipelineWritesLatinDomainWithSpokenColonPortAndSlashPath() {
        XCTAssertEqual(
            TextPipeline(mode: .prose).process("открой staging.example.com двоеточие 8080 слэш api").text,
            "Открой staging.example.com:8080/api"
        )
        XCTAssertEqual(
            TextPipeline(mode: .prose).process("открой сайт example.com: 5 причин").text,
            "Открой сайт example.com: 5 причин"
        )
    }
}
