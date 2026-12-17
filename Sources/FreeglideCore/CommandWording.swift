/// Words that both the language and the agent must read the same way. The language finds a recipe
/// command with these lists, and the agent checks the spoken text against the very same lists before it
/// runs a recipe, so the two can never disagree about which forms are allowed.
/// All entries are lowercase and split on single spaces.
public enum CommandWording {
    /// Verb phrases that start a recipe, such as «kjør oppskriften».
    public static let recipeCommands: [String] = [
        "kjør oppskrift", "kjør oppskriften", "kjør oppskrifta", "kjøre oppskrift", "kjøre oppskriften",
        "kjøre oppskrifta", "køyr oppskrift", "køyr oppskrifta", "køyre oppskrift", "køyre oppskrifta",
        "start oppskrift", "start oppskriften", "start oppskrifta", "bruk oppskrift", "bruk oppskriften",
        "bruk oppskrifta", "run recipe", "run the recipe"
    ]

    /// Words between the recipe verb and the name, as in «kjør oppskriften som heter Ukesrapport».
    public static let nameIntroducers: [[String]] = [
        ["som", "heter"], ["som", "heiter"], ["kalt"], ["med", "navn"], ["med", "namn"], ["named"], ["called"]
    ]

    /// Greetings and courtesy words that may come before any command. Longest first.
    public static let leadingFillers: [[String]] = {
        let brand = Brand.name.lowercased().split(separator: " ").map(String.init)
        var phrases: [[String]] = [brand]
        for greeting in ["hei", "hey", "hallo", "ok", "okei"] { phrases.append([greeting] + brand) }
        phrases += [
            ["kan", "du", "være", "så", "snill", "å"], ["kan", "du", "vere", "så", "snill", "å"],
            ["vær", "så", "snill", "og"], ["vær", "så", "snill", "å"], ["ver", "så", "snill", "og"],
            ["vær", "snill", "og"], ["kan", "du"], ["kunne", "du"], ["vennligst"], ["please"],
            ["jeg", "vil", "at", "du", "skal"], ["eg", "vil", "at", "du", "skal"], ["jeg", "vil", "gjerne"],
            ["eg", "vil", "gjerne"], ["jeg", "vil"], ["eg", "vil"], ["jeg", "ønsker", "å"], ["du", "kan"],
            ["bare"], ["berre"], ["eh"], ["ehm"], ["øh"], ["øhm"], ["eeh"], ["hmm"], ["mm"], ["altså"], ["ok"],
            ["okei"], ["okay"], ["så"], ["og"], ["gjerne"], ["hei"]
        ]
        return phrases.sorted { $0.count > $1.count }
    }()

    /// Courtesy words that may end any command.
    public static let trailingFillers: [[String]] = [
        ["takk", "skal", "du", "ha"], ["tusen", "takk"], ["vær", "så", "snill"], ["er", "du", "snill"],
        ["med", "en", "gang"], ["med", "ein", "gong"], ["for", "meg"], ["takk"], ["please"], ["da"], ["nå"],
        ["no"], ["fort"], ["kjapt"], ["raskt"], ["straks"], ["asap"], ["ok"], ["okei"]
    ]
}
