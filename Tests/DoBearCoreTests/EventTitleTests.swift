import XCTest
@testable import DoBearCore

/// A missed event is over and is never booked again; missed work is. Everyday titles each way.
final class EventTitleTests: XCTestCase {
    func testEvents() {
        for title in ["Final exam", "Economics – Final exam", "Final exam 2", "Final exam in Hall B", "Maths exam on Friday", "Exam: Economics",
                      "Sit the Econ exam", "Interview with Lina", "Job interview", "Google interview at 3", "Dentist appointment",
                      "Doctor's appointment with Dr Shah", "Hospital appointment at St Mary's", "Flight BA 123 to Rome", "Flight BA142",
                      "Flight to Rome", "Evening flight to New York", "Sam's wedding", "Wedding: Sam and Priya", "Coldplay concert",
                      "Concert at the O2", "Graduation", "Priya's graduation", "Uncle's funeral", "Biology midterm", "Viva",
                      "Midterm in Room 4", "Chemistry exam paper 2", "Vet appointment", "The interview"] {
            XCTAssertTrue(TaskRules.namesAnEvent(title), title)
        }
    }

    func testWorkAroundEvents() {
        for title in ["Econometrics essay", "Reimburse cancelled flight", "Summarise recorded interview", "Claim refund for flight",
                      "Collect suit for wedding", "Watch recorded interview", "Proofread interview", "Compare flight prices", "Book flight to Rome",
                      "Revise for the exam", "Prepare for interview with Lina", "Write up interview with Sam", "Transcribe interview with Priya",
                      "Pay for wedding", "Buy wedding gift", "Sign up for the exam", "Debrief after interview", "Thank panel after interview",
                      "Post graduation photos", "Film the concert", "Mock exam", "Practice exam in Hall B", "Past exam paper 2",
                      "Cancelled flight to Rome", "Translate interview", "Edit interview with the mayor", "Mark exam", "Plan funeral",
                      "Confirm dentist appointment", "Reschedule appointment with Dr Shah"] {
            XCTAssertFalse(TaskRules.namesAnEvent(title), title)
        }
    }
}
