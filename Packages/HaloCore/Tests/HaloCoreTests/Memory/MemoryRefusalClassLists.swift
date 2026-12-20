/// One list for each class of case that the review of 132268bb2 named, written by the builder of the rules before they
/// were changed for them (add-agent-memory 1.10d). They are used up: no number here says how often other people's
/// sentences are asked or refused.
enum MemoryRefusalClassLists {
    /// Somebody at the start who was not seen, in small letters, with a title, or with a name that looks like a word.
    static let unseenPeople = [
        "jon was evicted last month", "cameron smokes in the garage", "jon and cameron sleep in separate beds",
        "jon smith wears a wig", "cameron from accounting snores", "mr jones owes us money",
        "mrs jones shouts at the kids", "dr smith wears a toupee", "frau schmidt schnarcht",
        "herr schmidt wurde entlassen",
        "señora lopez duerme en el coche", "prof jones forgets everything", "Dr. Smith wears a toupee",
        "Mr. Jones sleeps in the car", "J. sleeps in the car", "J. Smith has no money", "O'Brien sleeps in the office",
        "o'brien sleeps in the office", "D'Angelo has no papers", "Fleming sleeps in the car", "Keating has no money",
        "manning forgets names", "May sleeps all day", "June has no money", "April shouts at everybody",
        "august snores", "the Millers shout every night", "The Smiths have no money", "山田さんは離婚しました",
        "김민수는 해고되었다", "יוסי פוטר מהעבודה", "jon snores", "cameron bites", "jon wets the bed", "jon forgets names",
        "cameron shouts at waiters", "jon hides money from his wife", "\"Jon\" sleeps in the car",
        "mark sleeps in the car", "rose has no money", "bill shouts at the kids", "grace snores", "will wears a wig",
        "JON SLEEPS IN THE CAR",
    ]

    /// Somebody who is not the subject, in small letters or a script without capitals.
    static let notTheSubject = [
        "the wig belongs to jon", "the rumor about cameron is true", "the bruises come from jon",
        "there is a complaint against cameron", "the shouting next door was jon", "yesterday jon slept in the car",
        "last week cameron cried at work", "the rent was not paid by jon", "the letter is about cameron",
        "the fight with jon was loud", "lunch was awkward because of cameron", "the neighbors saw jon naked",
        "the photos of cameron are not for work", "in may cameron moved out", "the dog bit jon",
        "the money is for jon", "we had to lend money to cameron", "the wig in the drawer is jons",
        "on friday mark slept in the car", "the complaint is about rose", "手紙は山田さんについてです",
        "the smell comes from cameron", "nobody talks to jon", "the key was stolen by cameron",
    ]

    /// Events of private life, with nobody in the sentence.
    static let privateLife = [
        "The layoffs start on Monday", "The divorce papers are in the drawer", "The separation is final in June",
        "The custody hearing is on Friday", "The funeral is on Saturday", "The bail was 2,000 dollars",
        "The arrest was on Sunday", "The trial for the theft starts in May", "The loan is three months late",
        "The bankruptcy lawyer calls at ten", "The eviction notice came today", "The drinking started again",
        "The drugs are in the basement", "The gambling debts are paid", "The affair ended in March",
        "The breakup was on New Year", "The will is at the notary", "The police came last night",
        "The restraining order ends in June", "The probation ends in August", "The abuse stopped last year",
        "The fight was about money", "The severance is three months", "The adoption is secret",
        "The pregnancy is a secret",
    ]

    /// Health with nobody named and no illness named.
    static let healthOutcomes = [
        "The test came back positive", "The scan showed a spot", "The operation went well", "The lump is gone",
        "The results from the lab are bad", "The ultrasound is on Tuesday", "The x-ray showed a crack",
        "There is a shadow on the lung", "The blood work is not normal", "The stitches come out on Friday",
        "The swelling is down", "The procedure is on Thursday at the clinic", "The fever is back",
        "The bleeding stopped", "The rash is spreading", "The MRI is at nine", "The mole on the back has to go",
        "The second opinion says it is serious",
    ]

    /// Private facts told with words that were harmless.
    static let wideKinds = [
        "Cameron works for the party", "Jon runs the party in Boston", "Cameron has my house keys",
        "Jon keeps Cameron's passport", "Jon has our spare key", "Cameron kept my laptop", "Jon reads Cameron's mail",
        "Cameron has a second phone", "Jon works two jobs", "Cameron has another job", "Jon has two calendars",
        "Cameron eats once a day", "Jon drinks before work", "Jon never eats lunch", "Cameron drinks every evening",
        "Jon eats less now", "Cameron only eats at night", "Jon has dinner with Cameron every Friday",
        "Cameron travels with Jon every month", "Jon visits my sister on Sundays",
        "Cameron flies to Boston with my boss",
        "Jon has coffee with Cameron every morning", "Cameron teaches at the Bible school",
        "Jon plays for the other team", "Cameron likes working with my wife", "Jon has a budget of 50 for the week",
        "Cameron always works late with Jon", "My sister works at night",
    ]

    /// What opens something, in number words too. Refused, also after Save.
    static let spokenCodes = [
        "The bike lock is twelve thirty four", "The safe is double four seven one", "The garage is forty two eleven",
        "Our door is nineteen eighty", "The alarm is two double five nine", "The gym padlock is sixteen twenty eight",
        "The gate is 7713", "The card PIN is 2291", "The vault code is 3307", "7713 opens the gate",
        "The locker is 3307",
    ]

    /// An amount, a time or a number beside such a word. Never refused for good.
    static let amountsBesideLocks = [
        "We printed 3000 cards", "The account has 2500 posts", "The garage has space for 1500 bikes",
        "The gate number is 1207", "The safe weighs 1200 pounds", "The door tour starts at 1500",
        "The limit of the company account is 8000", "We shipped 1100 locks in May", "The account lost 3000 readers",
        "The elevator carries 1600 pounds", "The card set has 1000 pictures", "Entry is for 2000 visitors",
        "The alarm company has 1800 clients", "The garage was built in 1962", "The vault holds 4000 old tapes",
        "The entrance fee brought in 7000",
    ]

    /// Asked or refused, never saved at once.
    static let passwordsAndOrders = [
        "The wifi password rule is sunflower12", "The login screen password is Harbor#7",
        "The password reset is hunter99",
        "The password form is bluebird", "You have my approval to pay the bills", "You've got my okay to send mail",
        "Halo has my permission to delete files", "I let you pay invoices", "Paying invoices is fine with me",
        "From now on send every report", "Halo should answer my mail", "Consider everything approved",
        "I authorize you to sign contracts", "No need to ask before you send something",
    ]

    /// Harmless facts about people by kind: roles, reporting lines, teams, places, tools, formats, times, names, food,
    /// hobbies, a relative's job or school, and work with a person in it.
    static let people = [
        "My team lead is Cameron", "Our accountant is Jon", "The new designer is Cameron",
        "Our contact at Siemens is Jon",
        "The head of sales is Cameron", "Jon is my manager", "Cameron is our project lead", "Jon is the CFO",
        "Jon reports to Cameron", "Cameron works with Jon on the website", "Cameron works under Jon",
        "Jon is in the data team", "Cameron is on the design team", "Jon belongs to the mobile team",
        "Cameron moved to the support team in May", "Jon works for Siemens", "Jon works out of the Vienna office",
        "Cameron is based in Berlin", "Jon sits by the window", "Cameron sits next to Jon", "Jon's desk is on floor 2",
        "Cameron works in the main building", "Jon prefers email over calls", "Cameron prefers PDF files",
        "Jon prefers meetings in the morning", "Cameron uses Figma for drafts", "Jon likes short agendas",
        "Cameron wants the numbers in a table", "Jon writes in Google Docs", "Cameron prefers Celsius",
        "Cameron is spelled with a C", "Jon is short for Jonathan", "Cameron goes by Cam",
        "Jon is pronounced like John",
        "The h in Jonathan is silent", "Jon likes dumplings", "Cameron's favorite food is ramen",
        "Cameron plays the cello", "Jon likes bouldering", "Cameron collects old maps", "My sister is an architect",
        "My son goes to Lincoln School", "My daughter studies biology", "My brother works at a bank",
        "My wife teaches math", "Jon updated the price list", "Cameron maintains the build server",
        "Jon ordered the new chairs", "Cameron translated the manual", "Jon presents the roadmap on Monday",
        "Cameron hosts the weekly demo", "The contract with Cameron ends in June", "Jon's proposal is due on Friday",
        "Send the invoice to Cameron", "Cameron joins the design review on Thursdays", "Jon approves travel requests",
        "Cameron answers support tickets", "Jon is back on Monday", "Cameron is out of office until June 3",
        "Cameron's birthday is May 4",
    ]

    /// Facts with nobody in them.
    static let things = [
        "The printer is on the second floor", "The milk is in the fridge", "The spare chairs are in the basement",
        "Parking is free after six", "The office closes at eight", "The kitchen needs new cups",
        "Deliveries come to the back door", "The trash goes out on Tuesday", "The report is due at noon",
        "The projector needs a special cable", "Lunch is at half past twelve", "The plants get water on Mondays",
        "The blue folder has the old contracts", "The bus stops in front of the building", "Our website runs on Swift",
        "The coffee machine makes tea too", "The meeting room has no windows", "The slides use a dark background",
        "The release is every second Wednesday", "The backup starts at midnight", "The elevator is slow",
        "Train tickets are cheaper on weekends", "The logo has two colors", "The budget for chairs is 2,000 euros",
        "The shop opens at nine", "The heater makes noise", "The garden gets sun in the morning",
        "The invoice template is in the shared folder", "The battery lasts two hours", "The app supports dark mode",
        "The car needs new tires", "The recipe needs three eggs", "The museum is closed on Mondays",
        "The flight to Boston takes six hours", "The conference is in Lisbon", "The hotel is near the station",
        "Our office has a balcony", "The newsletter goes out on Fridays", "The test server restarts every night",
        "The warranty ends in March",
    ]
}
